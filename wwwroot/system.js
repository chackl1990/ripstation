import { $, api, esc, icon } from './app.js'

function versions(info) {
  const { installed, windows } = info
  const build = installed.startsWith('v') ? installed : 'main · '+installed.slice(0,8)
  const system = windows ? [windows.release, windows.build && 'Build '+windows.build].filter(Boolean).join(' · ') : ''
  const card = (glyph, color, label, value, detail) => `<div class="card system-version">
    <span class="icon-label sub"><span class="tag ${color}">${icon(glyph)}</span>${label}</span>
    <strong>${esc(value)}</strong><span class="sub">${esc(detail)}</span></div>`
  return card('server', 'blue', 'RipStation', info.version+' · '+info.stage, 'Installed · '+build) +
    card('terminal-2', 'purple', 'Ruby', info.ruby+' · '+info.platform,
      'Installer Ruby · '+(info.installer_ruby || 'Unknown')+'  ·  Puma '+info.puma) +
    card('device-desktop', 'green', 'Operating system', windows?.name || 'Windows unavailable', system || 'No Windows version reported')
}

function showEncoders(results) {
  const panel = $('#encoder-matrix')
  const fingerprint = JSON.stringify(results)
  if (panel.fingerprint === fingerprint) return
  panel.fingerprint = fingerprint
  if (!results) {
    panel.textContent = 'Encoder checks require FFmpeg on the Windows station.'
    return
  }
  const modes = {h264_half:'H.264 Half', h264_full:'H.264 Full', h265_half:'H.265 Half', h265_full:'H.265 Full'}
  const errors = new Set()
  const rows = Object.entries(results).map(([name,checks])=>{
    const cells = Object.keys(modes).map(key=>{
      const result = checks[key]
      if (result === true) return '<td><span class="tag green">Ready</span></td>'
      if (result == null) return '<td><span class="tag">Checking…</span></td>'
      errors.add(name+' · '+result)
      return `<td><span class="tag amber" title="${esc(result)}">Unavailable</span></td>`
    })
    return `<tr><th scope="row">${esc(name)}</th>${cells.join('')}</tr>`
  })
  panel.innerHTML = `<div class="table-responsive"><table class="table table-vcenter mb-0" aria-label="3D encoder checks">
    <thead><tr><th>Encoder</th>${Object.values(modes).map(label=>`<th>${label} SBS</th>`).join('')}</tr></thead>
    <tbody>${rows.join('')}</tbody></table></div>
    <p class="form-hint">Startup test · 1920 × 1080 Half SBS and 3840 × 1080 Full SBS, High quality, Balanced preset. Each GPU job checks its own settings before reading.</p>
    ${errors.size?`<details><summary>Check details</summary>${[...errors].map(line=>`<p class="sub">${esc(line)}</p>`).join('')}</details>`:''}`
}

export function systemView(panel) {
  panel.innerHTML = '<div class="section-head"><h2>System</h2><a class="icon-label" href="#settings/updates">'+icon('cloud-download')+'Updates</a></div>' +
    `<div id="system-versions">Reading system information…</div>
     <p class="sub" id="ruby-path"></p>
     <section class="card" id="console-panel">
       <div class="section-title rowline">
         <div><h2 class="icon-label" id="console-label">${icon('terminal-2')}Ruby console</h2>
           <p id="console-since" class="sub mt-1"></p></div>
         <label class="form-check form-switch mb-0">
           <input type="checkbox" class="form-check-input" id="console-scroll" checked>Auto-scroll</label>
       </div>
       <textarea readonly spellcheck="false" wrap="off" id="ruby-console" aria-labelledby="console-label"
         placeholder="No Ruby output yet."></textarea>
       <div id="console-status" class="sub" role="status">Reading console…</div>
     </section>
     <div class="section-head"><h2>3D video encoders</h2><a href="#settings/paths" class="icon-label">${icon('adjustments')}Destinations</a></div>
     <section class="card" id="encoder-matrix">Checking encoders…</section>
     <div class="section-head"><h2>Tools</h2><a href="#settings/tools" class="icon-label">${icon('settings')}Tools &amp; processes</a></div>
     <div class="card" id="system-tools"></div>`
  const output = $('#ruby-console'), follow = $('#console-scroll'), status = $('#console-status')
  let reading = false, cursor = '', started, first = 0
  follow.onchange = () => { if (follow.checked) output.scrollTop = output.scrollHeight }
  output.refresh = async () => {
    if (reading || document.hidden) return
    reading = true
    try {
      const info = await api('system' + (cursor ? '?since='+encodeURIComponent(cursor) : ''))
      if (!output.isConnected) return
      const restarted = started !== info.started
      if (restarted) {
        started = info.started
        $('#system-versions').innerHTML = versions(info)
        $('#ruby-path').textContent = 'Ruby executable · '+info.executable
        $('#console-since').textContent = 'Started '+new Date(started).toLocaleString('en-GB')
      }
      showEncoders(info.encoders)
      const log = info.console
      if (log.text != null) {
        const { scrollTop, scrollLeft, selectionStart, selectionEnd } = output
        const removed = restarted ? 0 : Math.max(0, log.first - first)
        const offset = removed ? output.value.split('\n',removed).join('\n').length + 1 : 0
        output.value = log.text
        if (!restarted) {
          output.setSelectionRange(Math.max(0,selectionStart-offset), Math.max(0,selectionEnd-offset))
          output.scrollLeft = scrollLeft
        }
        output.scrollTop = follow.checked ? output.scrollHeight : restarted ? 0 :
          Math.max(0, scrollTop - removed * parseFloat(getComputedStyle(output).lineHeight))
        first = log.first
        cursor = log.cursor
      }
      status.className = 'sub'
      const message = 'Standard output and errors · Refreshes every 2 seconds' + (first && output.value ? ' · Recent lines only' : '')
      if (status.textContent !== message) status.textContent = message
    } catch (error) {
      status.className = 'danger'
      status.textContent = 'Console refresh failed · '+error.message
    } finally { reading = false }
  }
  output.refresh()
}

export function pollSystem() {
  $('#ruby-console')?.refresh()
}
