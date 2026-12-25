import { api, esc, icon } from './app.js'

// Keep the parent form and its unsaved values intact while selecting a
// destination, naming a folder or signing in to a server.
export function childDialog(title, content) {
  const box = document.createElement('dialog')
  box.className = 'card'
  box.setAttribute('aria-label', title)
  box.innerHTML = `<div class="rowline section-title"><h2>${esc(title)}</h2>
    <button type="button" class="btn btn-icon btn-ghost-secondary" aria-label="Close" data-dismiss>${icon('x')}</button></div>
    <div class="dialog-content">${content}</div>`
  box.addEventListener('click',e=>{
    if (e.target.closest('[data-dismiss]')) box.close()
  })
  box.addEventListener('close',()=>box.remove(),{once:true})
  document.body.append(box)
  box.showModal()
  return box
}

export function askName(title, label, initial='', max=255) {
  const box = childDialog(title, `<form class="file-inputs">
    <label><span class="form-label">${esc(label)}</span>
      <input class="form-control" autocomplete="off" required maxlength="${max}" value="${esc(initial)}"></label>
    <div class="actions"><button type="button" class="btn btn-default" data-dismiss>Cancel</button>
    <button type="submit" class="btn btn-primary">${initial?'Save':'Create'}</button></div></form>`)
  const input = box.querySelector('input')
  input.focus()
  input.select()
  box.querySelector('form').onsubmit = e=>{ e.preventDefault(); box.close(input.value.trim()) }
  return new Promise(resolve=>box.onclose=()=>resolve(box.returnValue))
}

export function signIn(target) {
  const box = childDialog('Connect to network share', `<form class="file-inputs" id="smb-login" autocomplete="off">
    <div><div class="form-label">Windows will connect to</div><code class="iso-name">${esc(target)}</code></div>
    <label><span class="form-label">Username</span>
      <input class="form-control" id="smb-user" required maxlength="513" autocomplete="off" placeholder="User or DOMAIN\\User"></label>
    <div><label class="form-label" for="smb-password">Password</label>
      <div class="path-control"><input class="form-control" type="password" id="smb-password" required maxlength="512" autocomplete="off">
      <button type="button" class="btn btn-default" id="smb-show">Show password</button></div></div>
    <label class="form-check mb-0"><input type="checkbox" class="form-check-input" id="smb-save">
      <span class="form-check-label">Remember credentials in Windows</span>
      <span class="form-hint d-block">Off by default. Temporary connections last up to Windows sign-out. Test connection always uses a temporary session.</span></label>
    <div id="smb-result" role="status" hidden></div>
    <div class="actions"><button type="button" class="btn btn-default" data-dismiss>Cancel</button>
      <button type="submit" class="btn btn-default" value="test">Test connection</button>
      <button type="submit" class="btn btn-primary" value="connect">Connect</button></div>
  </form>`)
  const form = box.querySelector('form'), password = box.querySelector('#smb-password')
  const result = box.querySelector('#smb-result'), user = box.querySelector('#smb-user')
  user.focus()
  box.querySelector('#smb-show').onclick=e=>{
    const show = password.type==='password'
    password.type = show ? 'text' : 'password'
    e.currentTarget.textContent = show ? 'Hide password' : 'Show password'
  }
  form.onsubmit = async e=>{
    e.preventDefault()
    const test = e.submitter?.value==='test'
    const remember = !test && box.querySelector('#smb-save').checked
    result.hidden=false
    result.className='sub'
    result.textContent='Connecting…'
    form.inert=true
    try {
      const data = await api('smb/connect',{target,user:user.value,password:password.value,remember})
      if (test) result.textContent=data.demo?'Simulation only. No credentials were saved.':'Connected temporarily. Select Connect to continue.'
      else box.close('connected')
    } catch (err) {
      result.className='danger'
      result.textContent=err.message
    } finally { form.inert=false }
  }
  return new Promise(resolve=>box.onclose=()=>{
    password.value=user.value=''
    resolve(box.returnValue==='connected')
  })
}

export async function withAccess(operation, active=()=>true) {
  try { return await operation() }
  catch (e) {
    if (!e.smb || !active()) throw e
    if (!await signIn(e.smb) || !active()) throw Error('Connection cancelled.')
    return operation()
  }
}

export async function writeTest(path,kind='cd') {
  const result = await withAccess(()=>api('test',{path,kind}))
  const rate = (result.speed/2**20).toFixed(1)
  const free = result.free==null ? 'Free space unavailable' : (result.free/2**30).toFixed(2)+' GiB free'
  return `1 MiB verified and removed · ${rate} MiB/s · ${free}`
}

export function networkPanel(form, go, message) {
  const names = form.querySelector('#network-hosts'), hint = form.querySelector('#network-note')
  const refresh = form.querySelector('#network-search')
  let saved = {}, hosts = [], loaded=false
  function render() {
    const row=(host,label,known)=>`<div class="network-row">
      <button type="button" data-host="${esc(host)}" title="\\\\${esc(host)}" class="btn btn-sm btn-ghost-secondary">
        ${icon('server')}<span class="cut">${esc(label)}</span></button>
      ${known?`<button type="button" data-manage="${esc(host)}" class="btn btn-sm btn-icon btn-ghost-secondary" aria-label="Manage ${esc(label)}">${icon('dots')}</button>`:''}</div>`
    const savedRows = Object.entries(saved).map(([host,name])=>row(host,name,true)).join('')
    const others = hosts.filter(h=>!Object.hasOwn(saved,h.toLowerCase())).map(h=>row(h,h,false)).join('')
    names.innerHTML = (savedRows?'<div class="network-caption">Saved</div>'+savedRows:'') +
      (others?'<div class="network-caption">Discovered</div>'+others:'')
  }
  names.onclick=async e=>{
    const btn=e.target.closest('button')
    if (!btn) return
    if (btn.dataset.host) return go('\\\\'+btn.dataset.host)
    const host=btn.dataset.manage
    const box=childDialog('Saved server',`<form class="file-inputs">
      <code class="iso-name">\\\\${esc(host)}</code>
      <label><span class="form-label">Display name</span><input class="form-control" value="${esc(saved[host])}" required maxlength="80"></label>
      <p class="form-hint">Removing this shortcut leaves Windows credentials and open connections intact.</p>
      <div class="actions"><button type="button" class="btn btn-ghost-danger me-auto" data-remove>Remove</button>
        <button type="button" class="btn btn-default" data-dismiss>Cancel</button>
        <button type="submit" class="btn btn-primary">Save</button></div></form>`)
    async function update(name) {
      box.close()
      try {
        saved=(await api('smb/bookmark',{host,name})).saved
        render()
      } catch (e) { message(e.message,true) }
    }
    box.querySelector('[data-remove]').onclick=()=>update(null)
    box.querySelector('form').onsubmit=e=>{ e.preventDefault(); update(box.querySelector('input').value) }
  }
  refresh.onclick=async()=>{
    refresh.disabled=true
    hint.textContent='Searching…'
    try {
      const result = await api('smb/discover')
      hosts=result.hosts
      if (!loaded) saved=result.saved
      hint.textContent=result.demo?'Simulation · Use sample credentials only.':hosts.length?'':'No computers found. Enter a UNC path above.'
      render()
    } catch { hint.textContent='Discovery unavailable. Enter a UNC path above.' }
    finally { refresh.disabled=false }
  }
  refresh.click()
  return servers=>{ loaded=true; saved=servers; render() }
}
