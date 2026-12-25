import { api, esc, icon, notice } from './app.js'

const pageSize = 10

// The timestamp includes the station's UTC offset, even when the browser is
// in another time zone. Preserve that offset across daylight saving changes.
function loginRow({time,ip,success,setup},data) {
  const offset = time.slice(19).replace('Z','+00:00')
  const lock = data.rules[ip]
  const known = lock==='whitelist'
  const ipText = esc(ip)
  const button = (action,label,disabled=false)=>
    `<button type="button" class="btn btn-sm btn-default" data-rule="${action}" ${disabled?'disabled':''}>${label}</button>`
  return `<tr data-ip="${ipText}">
    <td><time datetime="${esc(time)}">${esc(time.slice(0,10))}<br>
      <span class="sub">${esc(time.slice(11,19))} · UTC${esc(offset)}</span></time></td>
    <td><code>${ipText}</code>${ip===data.client?'<div class="sub">Your IP</div>':''}</td>
    <td><span class="tag ${success?'green':'red'}">${success?'Successful':'Failed'}</span>
      ${setup?'<div class="sub">Initial setup</div>':''}</td>
    <td><div class="actions" role="group" aria-label="Access rules for ${ipText}">
      ${button('whitelist',known?'Whitelisted':'Whitelist',known)}
      ${button('soft',lock==='soft'?'Soft locked':'Soft lock',known || !!lock)}
      ${button('hard',lock==='hard'?'Hard locked':'Hard lock',known || lock==='hard')}
    </div></td>
  </tr>`
}

function confirmRule(ip, action, client) {
  const self = ip===client ? ' This is your current IP.' : ''
  if (action==='whitelist') return confirm(`Whitelist ${ip}? The password is still required. This IP will be exempt from both locks while listed.`)
  if (action==='soft') return confirm(`Soft lock ${ip}? New sign-ins will be rejected until you unblock it. Existing sessions stay active.${self}`)
  return confirm(`Hard lock ${ip}? RipStation will close connections from this address until it is unblocked.${self}`)
}

export function loginLog(main, heading, tabs) {
  main.innerHTML=heading+`<section class="card" id="login-log">${tabs}
    <div class="filter">
      <input type="search" class="form-control" id="login-search" placeholder="Search client IP…" aria-label="Search client IP">
      <select class="form-select" id="login-result" aria-label="Filter sign-ins">
        <option value="">All results</option><option value="true">Successful</option><option value="false">Failed</option>
      </select>
      <button type="button" class="btn btn-default" id="refresh-logins">${icon('refresh')}Refresh</button>
    </div>
    <div class="login-info sub">
      <span>Station time · Latest 500 attempts</span>
      <a class="icon-label" href="#settings/network">Manage access rules ${icon('arrow-right')}</a>
    </div>
    <div class="login-message sub" role="status">Loading sign-ins…</div>
    <table aria-label="Login log" hidden>
      <thead><tr><th>Date and time</th><th>Client IP</th><th>Result</th><th>Actions</th></tr></thead>
      <tbody></tbody>
    </table>
    <div class="login-info" id="login-pages" hidden>
      <span class="sub" aria-live="polite"></span>
      <div class="actions"><button type="button" class="btn btn-default btn-sm" id="login-prev">Previous</button>
      <button type="button" class="btn btn-default btn-sm" id="login-next">Next</button></div>
    </div>
  </section>`
  const root=main.querySelector('#login-log'), find=selector=>root.querySelector(selector)
  const search=find('#login-search'), result=find('#login-result'), refresh=find('#refresh-logins')
  const table=find('table'), body=find('tbody'), message=find('.login-message')
  const pages=find('#login-pages'), prev=find('#login-prev'), next=find('#login-next')
  let data, start=0, lastRead=0, pending=false

  function render() {
    if (!data) return
    const term=search.value.trim().toLowerCase()
    const rows=data.entries.filter(row=>row.ip.includes(term) && (!result.value || String(row.success)===result.value))
    if (start>=rows.length) start=0
    const end=Math.min(start+pageSize,rows.length)
    message.hidden=!!rows.length
    message.textContent=data.entries.length?'No matching sign-ins.':'No sign-ins recorded yet.'
    table.hidden=pages.hidden=!rows.length
    body.innerHTML=rows.slice(start,end).map(row=>loginRow(row,data)).join('')
    pages.querySelector('span').textContent=`${start+1}–${end} of ${rows.length}`
    prev.disabled=!start
    next.disabled=end>=rows.length
  }

  async function load() {
    if (pending) return
    pending=refresh.disabled=true
    lastRead=Date.now()
    try {
      const current=await api('admin/logins')
      if (JSON.stringify(data)!==JSON.stringify(current)) {
        data=current
        render()
      }
    } catch (e) {
      data=null
      table.hidden=pages.hidden=true
      message.hidden=false
      message.textContent=e.message
    } finally { pending=refresh.disabled=false }
  }
  refresh.onclick=load
  root.poll=()=>{ if (!document.hidden && Date.now()-lastRead>=10000) load() }
  search.oninput=result.onchange=()=>{ start=0; render() }
  prev.onclick=()=>{ start=Math.max(0,start-pageSize); render() }
  next.onclick=()=>{ start+=pageSize; render() }
  body.onclick=async event=>{
    const button=event.target.closest('button[data-rule]')
    if (!button || !data || pending) return
    const ip=button.closest('tr').dataset.ip, action=button.dataset.rule
    if (!confirmRule(ip,action,data.client)) return
    pending=refresh.disabled=true
    button.disabled=true
    try {
      if (action==='whitelist') await api('admin/whitelist-login',{ip,confirm:true})
      else await api('admin/block',{rule:ip,lock:action,confirm:true})
      notice(`Access rule saved for ${ip}`)
    } catch (e) { notice(e.message,true) }
    finally {
      pending=refresh.disabled=button.disabled=false
      if (root.isConnected) await load()
    }
  }
  load()
}
