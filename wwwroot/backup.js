import { $, esc, icon, button, types, api, notice, dialog } from './app.js'

export function backupPanel(local) {
  return `<section class="form-box" id="backup">
    <h3>Backup &amp; Restore</h3>
    <div class="backup-part">
      <h4>${icon('download')} Export settings</h4>
      <p class="sub">Download the saved settings for all drives as JSON. Save any edits first. The file contains paths and network settings. Keep it private.</p>
      <div class="backup-options">
        <label class="form-check"><input class="form-check-input" id="include-history" type="checkbox">
          <span class="form-check-label">Include history</span><span class="form-hint">All recorded jobs, including older ones</span></label>
        <label class="form-check"><input class="form-check-input" id="include-logs" type="checkbox">
          <span class="form-check-label">Include logs</span><span class="form-hint">Job logs, daily events, launcher and console logs. The login log stays on this station.</span></label>
      </div>
      <div><button type="button" class="btn btn-primary" id="backup-export">${icon('download')} Export JSON</button></div>
    </div>
    <div class="backup-part">
      <h4>${icon('upload')} Import settings</h4>
      <p class="sub">Choose a RipStation JSON file to review changes. Import requires idle drives. Included history and logs replace the corresponding records on this station.</p>
      ${local ? '' : '<p class="form-hint">A remote import can replace the IP whitelist. Listener, trusted proxy, power and movie lookup changes require a local import on the station PC.</p>'}
      <div class="file-picker">
        <input type="file" id="backup-file" class="form-control" aria-label="RipStation backup file" accept="application/json,.json">
        <button type="button" class="btn btn-default" id="backup-preview" disabled>${icon('list-details')} Preview changes</button>
      </div>
      <p class="form-hint" id="backup-status" role="status">JSON up to 64 MiB. Only use files you trust.</p>
      <div id="backup-review" hidden></div>
    </div>
  </section>`
}

function title(key, sub) {
  if (key === 'monitored_processes') return 'Third-party processes'
  if (key === 'paths') return types[sub.replace(/_mkv$/, '')] + (sub.endsWith('_mkv') ? ' · MKV folder' : ' · Folder')
  if (key === 'video_formats') return types[sub] + ' · Format'
  if (key === 'drives') return 'Monitored drives'
  const field = $('#config').elements.namedItem(key)
  return field?.closest('label')?.querySelector('.form-label,.form-check-label')?.textContent || key
}

function text(value) {
  if (typeof value === 'boolean') return value ? 'On' : 'Off'
  if (Array.isArray(value)) return value.join(', ') || 'None'
  return String(value) || '—'
}

function changes({before,after}) {
  const rows = []
  function add(name, oldValue, newValue, always=false) {
    if (!always && JSON.stringify(oldValue) === JSON.stringify(newValue)) return
    rows.push(`<tr><th scope="row">${esc(name)}</th><td>${esc(text(oldValue))}</td><td>${esc(text(newValue))}</td></tr>`)
  }
  for (const [k,v] of Object.entries(after.settings)) {
    if (k === 'monitored_processes') {
      const describe = list => list.map(p=>`${p.path} ${p.arguments} · ${p.enabled?'Enabled':'Disabled'} · ${p.on?'On':'Off'}`)
      add(title(k), describe(before.settings[k]), describe(v))
    } else if (k === 'audio_options') {
      for (const [key,value] of Object.entries(v)) {
        const [codec,field]=key.split('_')
        add(codec.toUpperCase()+' · '+field, before.settings[k][key], value)
      }
    } else if (k === 'audio_speed_methods') {
      const method=value=>({standard:'SET CD SPEED',streaming:'SET STREAMING'})[value] || 'Automatic'
      for (const drive of new Set([...Object.keys(before.settings[k]),...Object.keys(v)])) {
        add('Drive '+drive+' speed command',method(before.settings[k][drive]),method(v[drive]))
      }
    } else if (k === 'audio_speeds') {
      const speeds=list=>list?.map(n=>n?n+'×':'Auto').join(' / ') || 'Default'
      for (const drive of new Set([...Object.keys(before.settings[k]),...Object.keys(v)])) {
        add('Drive '+drive+' repeat speeds',speeds(before.settings[k][drive]),speeds(v[drive]))
      }
    } else if (k === 'paths' || k === 'video_formats') {
      for (const [sub,value] of Object.entries(v)) add(title(k,sub),before.settings[k][sub],value)
    } else add(title(k),before.settings[k],v)
  }
  for (const [k,name] of [['history','History entries'],['logs','Log events'],['files','Log files']]) {
    if (k in after) add(name,before[k],after[k],true)
  }
  return rows.join('')
}

function review(data) {
  const rows = changes(data)
  const programsChanged = JSON.stringify(data.before.settings.monitored_processes) !== JSON.stringify(data.after.settings.monitored_processes)
  const sections = ['history','logs'].map(key =>
    `<span class="tag ${key in data.after ? 'amber':''}">${key === 'history'?'History':'Logs'} · ${key in data.after?'Replace':'Keep'}</span>`).join('')
  return `<div class="rowline"><h4>Review changes</h4><div class="actions">${sections}</div></div>
    <p class="sub">RipStation ${esc(data.version)} · ${esc(new Date(data.exported_at).toLocaleString('en-GB'))}</p>
    ${data.kept.length ? `<p class="sub">Kept on this PC due to remote access: ${esc(data.kept.map(k=>title(k)).join(', '))}</p>` : ''}
    ${data.restart ? '<p class="sub">Network settings take effect after a restart.</p>' : ''}
    ${programsChanged ? '<p class="danger">Check the EXE paths and start arguments before importing. Restoring these settings can immediately start or stop Windows programs.</p>' : ''}
    ${rows ? `<table class="compare"><thead><tr><th>Setting</th><th>Current</th><th>After import</th></tr></thead><tbody>${rows}</tbody></table>
    <p class="form-hint">Import saves a recovery copy in backups/before-import.json, replacing the previous recovery copy. Unsaved edits will be lost.</p>
    <div class="actions"><button type="button" id="backup-apply" class="btn btn-primary">${icon('replace')} Import backup</button>
    <button type="button" id="backup-cancel" class="btn btn-default">Cancel</button></div>` :
    '<p>The saved settings already match this file.</p>'}`
}

export function bindBackup(refresh, demo) {
  const file = $('#backup-file'), preview = $('#backup-preview'), panel = $('#backup-review')
  const status = $('#backup-status')
  function reset() {
    panel.hidden = true
    panel.replaceChildren()
    status.textContent = 'JSON up to 64 MiB. Only use files you trust.'
    status.classList.remove('danger')
    preview.disabled = !file.files.length
  }
  function fail(err) {
    reset()
    status.textContent = err.message
    status.classList.add('danger')
  }
  $('#backup-export').onclick = async e => {
    const btn = e.currentTarget
    btn.disabled = true
    try {
      await api('backup/export',{history:$('#include-history').checked, logs:$('#include-logs').checked})
      notice('Backup downloaded')
    } catch (err) { notice(err.message,true) } finally { btn.disabled = false }
  }
  file.onchange = reset
  preview.onclick = async () => {
    const upload = file.files[0]
    if (!upload) return
    reset()
    if (upload.size > 64*1024*1024) return fail(Error('Choose a JSON backup no larger than 64 MiB.'))
    file.disabled = preview.disabled = true
    status.textContent = 'Validating file…'
    try {
      const data = await api('backup/preview',upload)
      if (!panel.isConnected) return
      status.textContent = 'Backup validated. Review the changes below.'
      panel.innerHTML = review(data)
      panel.hidden = false
      const apply = $('#backup-apply')
      if (!apply) return
      $('#backup-cancel').onclick = () => { file.value = ''; reset() }
      apply.onclick = () => {
        const sections = ['settings','history','logs'].filter(k=>k in data.after)
        dialog('Import backup?',`<p>Replace ${esc(sections.join(', '))} with the reviewed data? Drives with media can start automatically after import.</p>
          <div class="actions">${button('close','Back','arrow-left')}
          <button type="button" class="btn btn-primary" id="confirm-import">${icon('check')} Confirm import</button></div>`)
        $('#confirm-import').onclick = async e => {
          e.currentTarget.disabled = true
          $('#modal').close()
          file.disabled = preview.disabled = apply.disabled = $('#backup-cancel').disabled = true
          status.textContent = 'Importing backup…'
          let result
          try {
            result = await api('backup/import',{token:data.token,confirm:true})
          } catch (err) { file.disabled = false; fail(err); return }
          reset()
          if (panel.isConnected) {
            try { await refresh() } catch { notice('Import complete. Reload Settings to see the new values.'); return }
          }
          if (result.restart) {
            dialog('Backup imported',`<p>Restart RipStation to apply network settings. Reconnect on port ${esc(result.port)}.</p>
              <div class="actions">${button('close','Later','clock')}${demo?'':button('restart','Restart RipStation','refresh','primary')}</div>`)
          } else notice('Backup imported')
        }
      }
    } catch (err) { fail(err) } finally { file.disabled = preview.disabled = false }
  }
}
