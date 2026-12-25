import { askName, childDialog, networkPanel, signIn, withAccess, writeTest } from './network.js'
import { $, api, button, dialog, esc, icon, notice } from './app.js'

const filePath = value => value.trim().replace(/^"(.*)"$/, '$1').replaceAll('/','\\')
const isImage = value => /\.iso$/i.test(filePath(value))
const isIndex = value => /\\(?:BDMV\\index\.bdmv|VIDEO_TS\\VIDEO_TS\.IFO)$/i.test(filePath(value))
const sourceKey = value => filePath(value).replace(/\\+$/,'').replace(/\\(?:BDMV(?:\\index\.bdmv)?|VIDEO_TS(?:\\VIDEO_TS\.IFO)?)$/i,'').toLowerCase()
const join = (folder, entry) => folder ? folder.replace(/[\\/]+$/,'')+'\\'+entry : entry
const bytes = n => n >= 2**30 ? (n/2**30).toFixed(2)+' GB' : (n/2**20).toFixed(1)+' MB'

// All ISO workflows share a directory. Destinations and programs keep their own.
const lastFolders = new Map()

function uniqueFiles(files) {
  const seen = new Set()
  return files.map(filePath).filter(file => {
    const key = sourceKey(file)
    if (!file || seen.has(key)) return false
    seen.add(key)
    return true
  })
}

export function mountImage(status, refresh, queue = null, series = null) {
  openPicker({type:'iso',status,refresh,queue,series})
}

export function bindPath(input, btn, type='folder') {
  function choose() {
    const value=filePath(input.value)
    const suffix = type==='folder' ? value.match(/\\[^\\]*\{[A-Z]+\}.*$/)?.[0] || '' : ''
    let initial = suffix ? value.slice(0,-suffix.length) : value
    if (/^[A-Z]:$/i.test(initial)) initial+='\\'
    if (type==='exe' && !initial.includes('\\')) initial=''
    openPicker({type,initial,choose:selected=>{
      input.value = suffix ? selected.replace(/\\$/,'')+suffix : selected
      input.dispatchEvent(new Event('input',{bubbles:true}))
      input.dispatchEvent(new Event('change',{bubbles:true}))
      input.focus()
    }})
  }
  btn.onclick=choose
  input.addEventListener('input',e=>{ if (e.inputType==='insertFromPaste') choose() })
  input.addEventListener('keydown',e=>{ if (e.key==='Enter') { e.preventDefault(); choose() } })
}

function openPicker({type,status={},refresh,queue,series,choose,initial}) {
  const iso=type==='iso', exe=type==='exe', directory=type==='folder'
  const jobs = !!(queue || series)
  const folderKey='ripstation.'+type+'Folder'
  const title=directory?'Choose destination':exe?'Choose a local program':series?'Quality tests':queue?'Add jobs':'Mount ISO'
  const match=value=>exe ? /\.exe$/i.test(filePath(value)) : iso && (isImage(value) || (jobs && isIndex(value)))
  const content=`${series ? `
    <div class="btn-group w-100 mb-3" role="group" aria-label="Test source">
      <button id="source-file" class="btn btn-primary" aria-pressed="true">${icon('folder-open')}ISO or folder</button>
      <button id="source-drive" class="btn btn-default" aria-pressed="false">${icon('disc')}Drive</button>
    </div>
    <form id="drive-picker" hidden>
      <div class="rowline mb-2"><label class="form-label mb-0" for="test-drive">DVD or Blu-ray on the station PC</label>
        <button type="button" class="btn btn-ghost-secondary btn-sm" id="refresh-drives">${icon('refresh')}Refresh</button></div>
      <select class="form-select" id="test-drive" required></select>
      <p class="form-hint" id="drive-note" role="status"></p>
      <p class="my-3">Leave the disc in place until the last test finishes. For a monitored drive, use Dashboard → Pause queue before inserting the disc. Resume after adding the tests.</p>
      <div class="actions">${button('close','Cancel','x')}<button class="btn btn-primary" type="submit" disabled>Next${icon('arrow-right')}</button></div>
    </form>` : ''}<form id="iso-picker">
    <label for="iso-path" class="form-label">${exe?'Local EXE or folder on the station PC':directory?'Destination on the station PC or network':jobs?'ISO, Blu-ray or DVD folder on the station PC or network':'ISO file or folder on the station PC'}</label>
    <div class="actions">
      <input id="iso-path" class="form-control" autocomplete="off" spellcheck="false" maxlength="4096"
        placeholder="${exe?'C:\\Program Files':'D:\\Rips or \\\\NAS\\Films'}">
      <button type="button" class="btn btn-default" id="iso-browse">${icon('folder-open')}Open folder</button>
    </div>
    <div class="iso-browser">
      <div class="file-toolbar">
        <button type="button" class="btn btn-sm btn-ghost-secondary" id="iso-home">${icon('device-desktop')}This PC</button>
        <button type="button" class="btn btn-sm btn-icon btn-ghost-secondary" id="file-back" aria-label="Back" title="Back" disabled>${icon('arrow-left')}</button>
        <button type="button" class="btn btn-sm btn-icon btn-ghost-secondary" id="file-forward" aria-label="Forward" title="Forward" disabled>${icon('arrow-right')}</button>
        <button type="button" class="btn btn-sm btn-ghost-secondary" id="iso-up" disabled>Up</button>
        <button type="button" class="btn btn-sm btn-icon btn-ghost-secondary" id="file-refresh" aria-label="Refresh folder" title="Refresh folder">${icon('refresh')}</button>
        <span class="cut sub" id="iso-location"></span>
        <input type="search" class="form-control form-control-sm" id="file-search" aria-label="Search this folder" placeholder="Search this folder">
      </div>
      <div class="file-columns">
        ${exe?'':`<aside class="file-network">
          <div class="rowline"><b>Network</b><button type="button" class="btn btn-sm btn-ghost-secondary" id="network-search">Discover</button></div>
          <div id="network-hosts"></div><div class="sub" id="network-note"></div>
        </aside>`}
        <div class="file-main">
          <div id="iso-files" role="group" aria-label="Folders${directory?'':' and '+type.toUpperCase()+' files'}"></div>
          <div class="rowline" id="iso-pages" hidden><button type="button" class="btn btn-default btn-sm" id="iso-prev">Previous</button>
            <span class="sub"></span><button type="button" class="btn btn-default btn-sm" id="iso-next">Next</button></div>
        </div>
      </div>
      ${exe?'':`<div class="file-toolbar file-bottom">
        <button type="button" class="btn btn-sm btn-default" id="new-folder" disabled>${icon('plus')}New folder</button>
        <button type="button" class="btn btn-sm btn-default" id="file-test" disabled>Test write</button>
        <button type="button" class="btn btn-sm btn-ghost-secondary ms-auto" id="file-connect" hidden>Connect…</button>
      </div>`}
    </div>
    <div id="iso-other" hidden></div>
    ${queue ? `<div class="actions">
      <label class="form-check me-auto m-0"><input type="checkbox" class="form-check-input" id="iso-recurse" checked>Include subfolders</label>
      <button type="button" class="btn btn-default" id="iso-scan" disabled>${icon('folder')}Add folder</button>
    </div>
    <label for="iso-paths" class="form-label">Selected sources · One path per line</label>
    <textarea id="iso-paths" rows="4" class="form-control" spellcheck="false" placeholder="Select ISOs or add folders above, or paste local and UNC paths"></textarea>
    <p class="form-hint">Choose a movie folder, BDMV, VIDEO_TS or the index file. Each movie appears once per selection.</p>` :
    exe ? '<p class="form-hint">Only local programs on the station PC are available. Review the path before saving settings.</p>' :
    directory ? '<p class="form-hint">Choose a folder or enter a UNC path. Windows may ask for credentials. The write test creates, verifies and removes a 1 MiB file.</p>' :
    series ? '<p class="form-hint">Choose a DVD or Blu-ray folder or ISO. Next, set the output, encoder and quality values.</p>' :
    `<p class="form-hint">${status.demo?'Simulation uses sample files. ':''}Windows mounts the image read-only. The rip uses the saved format and destination for the detected disc type. New mounts eject after success.</p>`}
    <div id="iso-note" role="status" hidden></div>
    <div class="actions">${choose?'<button type="button" class="btn btn-default" data-dismiss>Cancel</button>':button('close','Cancel','x')}<button type="submit" class="btn btn-primary" id="iso-start" disabled>${directory?'Select folder':exe?'Select EXE':queue || series ? 'Next' + icon('arrow-right') : icon('disc') + 'Mount and rip'}</button></div>
  </form>`
  if (!choose) dialog(title,content)
  const box=choose?childDialog(title,content):$('#modal')
  const find=id=>box.querySelector('#'+id)
  const form = find('iso-picker'), path = find('iso-path'), list = find('iso-files'), location = find('iso-location')
  const other = find('iso-other'), pages = find('iso-pages'), start = find('iso-start'), note = find('iso-note')
  const home = find('iso-home'), up = find('iso-up'), browse = find('iso-browse'), prev = find('iso-prev'), next = find('iso-next')
  const paths = find('iso-paths'), scan = find('iso-scan'), search=find('file-search')
  const back=find('file-back'), forward=find('file-forward'), create=find('new-folder'), test=find('file-test'), connect=find('file-connect')
  if (series) bindTestSource(form, series)
  let folder = '', parent = '', offset = 0, version = 0, busy = false, navigable=false, discFolder=false, searchTimer, demo=false
  const trail=[], active=()=>form.isConnected && box.open
  let cursor=-1
  const showServers=exe?null:networkPanel(form,value=>go(value),message)
  box.addEventListener('close',()=>{ ++version; clearTimeout(searchTimer) },{once:true})
  const selected = () => uniqueFiles(paths.value.split(/\r?\n/))
  const withInput = () => match(path.value) ? uniqueFiles([...selected(), path.value]) : selected()
  const append = (files = []) => {
    const previous = withInput()
    const combined = uniqueFiles([...previous, ...files])
    paths.value = combined.join('\n')
    path.value = folder
    path.oninput()
    paths.scrollTop = paths.scrollHeight
    return combined.length - previous.length
  }
  const resolve = async files => {
    const recursive = queue ? find('iso-recurse').checked : null
    const result = await withAccess(()=>api('files/sources',{paths:files,recursive}),active)
    return result.sources
  }
  if (queue) {
    paths.oninput = e => {
      if (e.inputType === 'insertFromPaste') paths.value = selected().join('\n')
      path.oninput()
    }
    paths.onchange = () => { paths.value = selected().join('\n') }
    path.onpaste = e => {
      const lines = e.clipboardData.getData('text/plain').split(/\r?\n/).filter(line=>line.trim())
      if (lines.length < 2) return
      e.preventDefault()
      append(lines)
    }
    scan.onclick = async () => {
      busy = form.inert = true
      message('Looking for ISO files and disc folders…')
      try {
        const sources = await resolve([filePath(path.value)])
        if (!active()) return
        const added = append(sources.map(row=>row.source))
        const type = sources.some(row=>row.folder_kind) ? 'sources' : 'ISO files'
        message(sources.length===1 ? (added?'Source added.':'Already selected.') : `${added} of ${sources.length} ${type} added.`)
      } catch (e) { message(e.message,true) }
      finally { busy = form.inert = false; start.disabled = !selected().length && !match(path.value) }
    }
  }
  function message(text, error=false) {
    note.hidden = !text
    note.textContent = text
    note.className = error ? 'danger' : 'sub'
  }
  path.oninput = event => {
    const current = filePath(path.value)
    const file = match(current)
    const marked = new Set((queue ? selected() : [current]).map(sourceKey))
    const canScan = jobs && current && (current!==folder || navigable) && !file
    const direct = canScan && (series || current!==folder || discFolder)
    start.disabled = busy || (directory ? !navigable || current!==folder : !file && !(queue && marked.size) && !direct)
    message(!queue && status.paused ? 'The queue is paused. Resume it to start the rip.' : '')
    if (queue) {
      scan.disabled = !canScan
      browse.innerHTML = file ? icon('plus')+(isImage(current)?'Add ISO':'Add disc folder') : icon('folder-open')+'Open folder'
      browse.disabled = file && marked.has(sourceKey(current))
      if (browse.disabled) message('This source is already selected.')
    }
    list.querySelectorAll('button').forEach(b=>{
      const chosen = (queue || !b.dataset.folder) && marked.has(sourceKey(b.dataset.path))
      b.classList.toggle('selected',chosen)
      b.disabled = !!queue && chosen && !b.dataset.folder
    })
    if (connect) connect.hidden=!/^\\\\[a-z0-9_-][a-z0-9._-]*(?:\\|$)/i.test(current)
    if (event?.inputType==='insertFromPaste') go(current)
  }
  async function load(value, skip=0, restoring=false, index=null, query='') {
    if (busy) return
    clearTimeout(searchTimer)
    if (queue) scan.disabled = true
    if (create) create.disabled=test.disabled=true
    navigable=false
    const id = ++version
    const current=()=>id===version && active()
    const before=path.value
    list.textContent = 'Loading folders…'
    pages.hidden = other.hidden = true
    search.value=query
    path.oninput()
    try {
      const result = await withAccess(()=>api('files/browse',{path:value,type:jobs?'job':type,query,offset:skip}),current)
      if (!current()) return
      folder = result.path
      if (result.selected && queue && path.value===before) append([result.selected])
      if (path.value===before || path.value===folder) path.value = queue ? folder : result.selected || folder
      lastFolders.set(type,folder)
      try { localStorage.setItem(folderKey,folder) } catch { /* Storage may be disabled. */ }
      if (index!==null) cursor=index
      else if (trail[cursor]!==folder) {
        trail.splice(cursor+1)
        trail.push(folder)
        cursor=trail.length-1
      }
      back.disabled=cursor<=0
      forward.disabled=cursor>=trail.length-1
      showServers?.(result.saved)
      parent = result.parent
      offset = result.offset ?? skip
      location.textContent = location.title = folder || 'Drives'
      up.disabled = !folder
      demo=result.demo
      navigable=!!folder && !result.server
      discFolder = /\\(?:BDMV|VIDEO_TS)\\?$/i.test(folder) ||
        result.entries.some(row=>row.folder && /^(BDMV|VIDEO_TS)$/i.test(row.name))
      if (create) {
        create.disabled=!navigable
        test.disabled=!navigable || demo
      }
      list.replaceChildren()
      for (const entry of result.entries) {
        const b = document.createElement('button')
        b.type = 'button'
        b.dataset.path = join(folder,entry.name)
        if (entry.folder) b.dataset.folder = 'true'
        b.title = b.dataset.path
        b.innerHTML = `${icon(entry.folder?'folder':exe?'terminal-2':'disc')}<span class="cut">${esc(entry.name)}</span>
          ${entry.folder ? icon('arrow-right') : `<span class="sub">${bytes(entry.bytes)}</span>`}`
        b.onclick = () => {
          if (entry.folder) return go(b.dataset.path)
          if (queue) return append([b.dataset.path])
          path.value = b.dataset.path
          path.oninput()
        }
        list.append(b)
      }
      if (!result.entries.length) list.textContent = query?'No matches in this folder.':result.server?'No visible shares. Enter a full UNC path.':'No matching files or folders here.'
      pages.hidden = result.total <= 250
      pages.querySelector('span').textContent = `${offset+1}–${offset+result.entries.length} of ${result.total}`
      prev.disabled = !offset
      next.disabled = offset+result.entries.length >= result.total
      list.scrollTop = 0
      path.oninput()
      list.querySelector('.selected')?.scrollIntoView({block:'nearest'})
      if (iso && !queue && !series && result.other_drives?.length) {
        other.hidden = false
        other.innerHTML = '<div class="form-label">Already mounted in Windows</div>' +
          result.other_drives.map(d=>`<div class="rowline"><b>Drive ${esc(d)}:</b><div class="actions">
            <button type="button" class="btn btn-default btn-sm" data-use="${esc(d)}">Select ISO</button>
            ${button('eject-iso','Eject ISO','eject','ghost-secondary btn-sm',`data-letter="${esc(d)}"`)}</div></div>`).join('')
      }
    } catch (e) {
      if (!current()) return
      if (restoring && value) {
        if (path.value===value) path.value = ''
        return load('')
      }
      list.textContent = 'Check the path or choose another location.'
      message(e.message,true)
    }
  }
  other.onclick = async e => {
    const btn = e.target.closest('[data-use]')
    if (!btn || busy) return
    btn.disabled = true
    try {
      const image = await api('iso/inspect',{drive:btn.dataset.use})
      path.value = image.path
      path.oninput()
      message('This image is already mounted and will stay mounted after the rip.')
    } catch (err) { message(err.message,true) }
    finally { btn.disabled = false }
  }
  function go(value, index=null) {
    if (busy) return
    path.value=value
    return load(value,0,false,index)
  }
  home.onclick = () => go('')
  up.onclick = () => go(parent)
  back.onclick=()=>go(trail[cursor-1],cursor-1)
  forward.onclick=()=>go(trail[cursor+1],cursor+1)
  find('file-refresh').onclick=()=>load(folder,0,false,null,search.value)
  prev.onclick = () => load(folder,offset-250,false,null,search.value)
  next.onclick = () => load(folder,offset+250,false,null,search.value)
  search.oninput=()=>{
    clearTimeout(searchTimer)
    searchTimer=setTimeout(()=>load(folder,0,false,null,search.value),250)
  }
  search.onkeydown=e=>{
    if (e.key==='Enter') { e.preventDefault(); load(folder,0,false,null,search.value) }
  }
  if (create) create.onclick=async()=>{
    const name=await askName('New folder','Folder name')
    if (!name || !active()) return
    try {
      const result=await withAccess(()=>api('files/mkdir',{path:folder,name}),active)
      if (active()) go(result.path)
    } catch (e) { message(e.message,true) }
  }
  if (connect) connect.onclick=async()=>{
    const value=filePath(path.value)
    const target=value.split('\\').slice(0,4).join('\\').replace(/\\+$/,'')
    if (await signIn(target) && active()) go(value)
  }
  if (test) test.onclick=async()=>{
    test.disabled=true
    const at=folder
    message('Writing and verifying 1 MiB…')
    try {
      const report=await writeTest(at)
      if (at===folder) message(report)
    } catch (e) { message(e.message,true) }
    finally { test.disabled=!navigable || demo }
  }
  browse.onclick = () => {
    const value = filePath(path.value)
    if (queue && match(value)) {
      append()
      path.select()
    } else go(value)
  }
  path.onkeydown = e => {
    if (e.key==='Enter') { e.preventDefault(); browse.click() }
  }
  form.onsubmit = async e => {
    e.preventDefault()
    if (start.disabled) return
    const value=filePath(path.value)
    let files=queue?withInput():[value]
    if (queue && value && !match(value) && (value!==folder || !files.length)) files=uniqueFiles([...files,value])
    ++version
    busy = form.inert = true
    try {
      if (choose) {
        if (exe) {
          const result=await api('files/browse',{path:value,type,query:'',offset:0})
          if (!result.selected) throw Error('Choose an EXE file.')
        }
        if (active()) { box.close(); choose(value) }
        return
      }
      message('Checking read access…')
      if (jobs) {
        const sources = await resolve(files)
        if (!active()) return
        if (series) {
          const item = sources[0]
          return series(item)
        }
        return queue(sources)
      }
      await withAccess(()=>api('files/check',{paths:files}),active)
      if (!active()) return
      message('Waiting for Windows to mount the ISO…')
      const result = await api('iso/mount',{path:value})
      if (active()) box.close()
      notice(`ISO ready on drive ${result.letter}: · ${result.paused?'Queue paused':'Rip queued'}`)
      await refresh()
    } catch (err) {
      busy = form.inert = false
      path.oninput()
      message(err.message,true)
    }
  }
  let last=lastFolders.get(type)||''
  try { last=localStorage.getItem(folderKey)||last } catch { /* Use the in-memory folder. */ }
  path.value=initial || last
  load(path.value,0,!initial)
  path.focus()
  path.select()
}

function bindTestSource(files, series) {
  const form = $('#drive-picker'), select = $('#test-drive'), hint = $('#drive-note')
  const refresh = $('#refresh-drives'), next = form.querySelector('[type=submit]')
  const fileTab = $('#source-file'), driveTab = $('#source-drive')
  let drives = []
  async function loadDrives() {
    const previous = select.value
    refresh.disabled = select.disabled = next.disabled = true
    hint.textContent = 'Checking optical drives…'
    select.replaceChildren()
    try {
      drives = await api('jobs/drives')
      if (!form.isConnected) return
      for (const drive of drives) {
        const label = [`Drive ${drive.letter}:`, drive.label, drive.model, drive.reason].filter(Boolean).join(' · ')
        const option = new Option(label, drive.letter)
        option.disabled = !drive.disc_key
        select.add(option)
      }
      const available = drives.filter(d=>d.disc_key)
      const choice = available.find(d=>d.letter===previous) || available[0]
      if (choice) select.value = choice.letter
      else select.prepend(new Option('No video disc available', '', true, true))
      next.disabled = !choice
      hint.textContent = choice ? 'Each quality setting reads the same excerpt directly from this drive.' :
        'Insert a readable DVD or Blu-ray in an idle drive, then click Refresh.'
    } catch (e) { hint.textContent = e.message }
    finally { refresh.disabled = select.disabled = false }
  }
  for (const tab of [fileTab, driveTab]) tab.onclick = () => {
    for (const button of [fileTab,driveTab]) {
      button.className = button===tab ? 'btn btn-primary' : 'btn btn-default'
      button.setAttribute('aria-pressed',String(button===tab))
    }
    form.hidden = tab===fileTab
    files.hidden = !form.hidden
    if (files.hidden && !refresh.disabled) loadDrives()
  }
  refresh.onclick = loadDrives
  form.onsubmit = e => {
    e.preventDefault()
    const source = drives.find(d=>d.letter===select.value && d.disc_key)
    if (source && !next.disabled) series({source:source.label},source)
  }
}

export async function ejectImage(drive, row, refresh) {
  const image = row?.image_path ? {path:row.image_path} : await api('iso/inspect',{drive})
  dialog(`Eject ISO from ${drive}:?`,`<p class="iso-name">${esc(image.path)}</p>
    <div class="actions">${button('close','Cancel','x')}
      <button type="button" class="btn btn-primary" id="iso-eject">${icon('eject')}Eject ISO</button></div>`)
  $('#iso-eject').onclick = async e => {
    const btn = e.currentTarget
    btn.disabled = true
    try {
      await api('iso/eject',{drive,path:image.path,confirm:true})
      if (btn.isConnected) $('#modal').close()
      notice('ISO ejected from '+drive+':')
      await refresh()
    } catch (err) { btn.disabled=false; notice(err.message,true) }
  }
}
