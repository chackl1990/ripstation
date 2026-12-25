import { $, api, button, dialog, esc, icon, notice } from './app.js'

const sources = {release:'Latest release', prerelease:'Latest pre-release', main:'main'}
const targets = {release:'Update to latest Release', prerelease:'Update to latest pre-Release',
  custom:'Update to custom release', main:'Update to main'}
const phases = {checking:'Checking GitHub…', downloading:'Downloading and verifying…',
  waiting:'Verified · Waiting for active jobs and tools to finish', verifying:'Rechecking main…',
  installing:'Restarting RipStation…'}
const options = (values, current) => Object.entries(values).map(([v,name])=>
  `<option value="${v}" ${v===current?'selected':''}>${name}</option>`).join('')
const date = value => new Date(value).toLocaleString('en-GB',{dateStyle:'medium',timeStyle:'short'})

export function updatesPanel(c) {
  return `<section class="form-box" id="updates">
    <div class="rowline"><h3>Software updates</h3><span class="tag" id="installed-build"></span></div>
    <div class="cols">
      <label><span class="form-label">Automatic checks</span><select name="update_mode" class="form-select">
        ${options({off:'Disabled',notify:'Check and notify'},c.update_mode)}</select></label>
      <label><span class="form-label">Notification source</span><select name="update_source" class="form-select">
        ${options(sources,c.update_source)}</select></label>
    </div>
    <p class="form-hint">Check at startup and every 24 hours. Save settings to apply these preferences. Installation always requires confirmation.</p>
    <div class="update-card">
      <div class="actions">
        <label><span class="form-label">Manual update</span><select id="update-target" class="form-select">
          ${options(targets,c.update_source)}</select></label>
        <button type="button" class="btn btn-default" id="check" disabled>${icon('refresh')}Check for updates</button>
      </div>
      <label id="custom-release" hidden><span class="form-label">Published release</span><select id="release-list" class="form-select"></select></label>
      <div id="release" aria-live="polite"></div>
      <div id="update-state" role="status" hidden></div>
    </div>
    <p class="form-hint">Application updates replace RipStation only. Keep this page open to see the result after restart.</p>
    <div class="update-card">
      <div class="rowline"><h3>Ruby runtime</h3><span class="tag" id="ruby-current"></span></div>
      <div class="rowline"><span class="sub">Latest stable RubyInstaller · Windows x64</span>
        <button type="button" class="btn btn-default" id="check-ruby" disabled>${icon('refresh')}Check Ruby version</button></div>
      <div id="ruby-release" aria-live="polite"></div>
      <p class="form-hint">Ruby updates include FFI. Puma updates with RipStation. Media tools stay in place. Use the Windows installer to update them separately.</p>
    </div>
    <div><h3>Update history</h3><div id="update-history"></div></div>
  </section>`
}

let boot
export function renderUpdates(update) {
  if (!update) return
  if (boot && boot !== update.boot) {
    if ($('#updates') && !$('#updates').hidden) history.replaceState(null,'','#settings/updates')
    location.reload()
    return
  }
  boot = update.boot
  const banner = $('#update-banner')
  const text = update.target ? `${update.target} · ${phases[update.phase]}` :
    update.available ? `Update available · ${update.available}` : ''
  if (banner.dataset.text !== text) {
    banner.dataset.text = text
    banner.hidden = !text
    banner.innerHTML = `${icon('cloud-download')}<span>${esc(text)}</span>${icon('arrow-right')}`
    banner.onclick = event => {
      const tab = $('[data-tab="updates"]')
      if (tab) {
        event.preventDefault()
        tab.click()
        if (update.channel && !update.target) $('#update-target').value = update.channel
        $('#update-target').dispatchEvent(new Event('change'))
      }
    }
  }
  const panel = $('#updates')
  if (panel && !panel.hidden) panel.refresh?.(update.revision)
}

export function bindUpdates() {
  const panel = $('#updates'), mode = $('[name=update_mode]'), source = $('[name=update_source]')
  const target = $('#update-target'), check = $('#check'), list = $('#release-list')
  const checkRuby = $('#check-ruby'), rubyResult = $('#ruby-release')
  const result = $('#release'), status = $('#update-state')
  let data, loading = false
  mode.onchange = () => { source.disabled = mode.value === 'off' }
  mode.onchange()

  async function send(action, body) {
    try {
      await api('updates/'+action,body)
      await panel.refresh()
    } catch (e) { notice(e.message,true) }
  }
  function review(item) {
    const ruby = item.source==='ruby'
    const warning = item.older ? 'This version is older than the installed version. Check settings compatibility before downgrading.' :
      item.source==='main' ? 'This is a development build with passing Ruby and Windows tests.' :
      item.prerelease ? 'This is a pre-release.' : ''
    dialog('Install '+item.tag+'?',`${warning?`<p class="tag amber">${esc(warning)}</p>`:''}
      <p>RipStation will pause new jobs, verify the download and restart when all drives are idle.</p>
      <p>${ruby?'Only the local Ruby runtime and its gems will change. ':''}Settings, accounts, job history and media stay in place. If the dashboard fails to start, the launcher restores the previous ${ruby?'runtime':'application'}.</p>
      <div class="actions">${button('close','Back','arrow-left')}
        <button type="button" class="btn btn-primary" id="confirm-update">Install and restart</button></div>`)
    $('#confirm-update').onclick = () => {
      $('#modal').close()
      send('install',{confirm:true,token:item.token})
    }
  }
  function renderRuby() {
    const checked = data.checks.ruby, item = checked?.items[0]
    $('#ruby-current').textContent = 'Installed · '+(item?.installed || data.ruby || 'Unknown')
    checkRuby.disabled = !data.enabled || data.phase!=='idle'
    if (!data.enabled) rubyResult.textContent = 'Start RipStation with the Windows launcher to check Ruby.'
    else if (data.phase==='checking' && data.source==='ruby') rubyResult.textContent = 'Checking RubyInstaller…'
    else if (checked?.error) rubyResult.innerHTML = `<span class="danger">${esc(checked.error)}</span>`
    else if (item) {
      rubyResult.innerHTML = `<div class="rowline"><a href="${esc(item.url)}" target="_blank" rel="noopener noreferrer">${esc(item.tag)}</a>
        ${!item.newer?'<span class="tag green">Up to date</span>':data.ruby_updates?
          `<button type="button" class="btn btn-primary" id="install-ruby" ${checkRuby.disabled?'disabled':''}>${icon('download')}Update Ruby</button>` :
          '<span class="sub">Run stop.bat and start.bat once to load the new launcher before updating Ruby.</span>'}</div>`
      if ($('#install-ruby')) $('#install-ruby').onclick = () => review(item)
    } else rubyResult.textContent = ''
  }
  function renderSelection() {
    if (!data) return
    const source = target.value, checked = data.checks[source]
    const item = checked?.items[source==='custom' ? list.selectedIndex : 0]
    const stamp = checked ? `<span class="sub">Last checked ${date(checked.time)}</span>` : ''
    if (!data.enabled) {
      result.textContent = 'Start RipStation with the Windows launcher to check and install updates.'
    } else if (checked?.error) {
      result.innerHTML = `<div class="danger">${esc(checked.error)}</div>${stamp}`
    } else if (item) {
      const label = item.current ? 'Installed' : item.older ? 'Older version' : item.newer ? 'Available' : 'Different build'
      const action = item.current ? '' : item.digest ?
        `<button type="button" id="install-update" class="btn btn-primary" ${data.phase==='idle'?'':'disabled'}>${icon('download')}Install update</button>` :
        '<span class="danger">No verified RipStation.zip</span>'
      result.innerHTML = `<div class="rowline"><div><div class="actions">
        <a href="${esc(item.url)}" target="_blank" rel="noopener noreferrer" class="icon-label">${esc(item.tag)} ${icon('arrow-up-right')}</a>
        <span class="tag ${item.older?'amber':'green'}">${label}</span></div>${stamp}</div>${action}</div>`
      if ($('#install-update')) $('#install-update').onclick = () => review(item)
    } else {
      result.textContent = source==='custom' ? 'Check for updates to list packaged releases.' :
        source==='main' ? 'Only the current main commit with passing Ruby and Windows tests is eligible.' :
        'Check GitHub for a published package.'
    }
  }
  function render() {
    if (!data) return
    check.disabled = target.disabled = list.disabled = !data.enabled || data.phase!=='idle'
    const items = data.checks.custom?.items || []
    const selected = list.value
    list.replaceChildren(...items.map(r=>new Option(`${r.tag} · ${r.prerelease?'Pre-release':'Release'}${r.current?' · Installed':''}`,r.ref)))
    if (items.some(r=>r.ref===selected)) list.value = selected
    $('#custom-release').hidden = target.value!=='custom' || !items.length
    renderSelection()
    renderRuby()
    status.hidden = !data.error && data.phase==='idle'
    status.innerHTML = data.error ? `<span class="danger">${esc(data.error)}</span>` :
      `<div class="rowline"><span>${data.target?esc(data.target)+' · ':''}${phases[data.phase] || ''}</span>
      ${data.phase==='waiting'?'<button type="button" class="btn btn-default" id="cancel-update">Cancel update</button>':''}</div>`
    if ($('#cancel-update')) $('#cancel-update').onclick = () => send('cancel',{})
    $('#installed-build').textContent = 'Installed · ' + (data.installed.startsWith('v') ? data.installed : 'main '+data.installed.slice(0,8))
    $('#update-history').innerHTML = data.history.map(row=>`<div><time class="sub">${date(row.time)}</time>
      <span class="${row.level==='error'?'danger':''}">${esc(row.message)}</span></div>`).join('') || '<p class="sub">No checks or installations yet.</p>'
  }
  panel.refresh = async revision => {
    if (loading || (data && data.revision===revision)) return
    loading = true
    try {
      data = await api('updates')
      if (panel.isConnected) render()
    } catch (e) { result.textContent = e.message }
    finally { loading = false }
  }
  check.onclick = () => send('check',{source:target.value})
  checkRuby.onclick = () => send('check',{source:'ruby'})
  target.onchange = render
  list.onchange = renderSelection
}
