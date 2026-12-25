import { $, api, button, dialog, esc, icon, notice } from './app.js'
import { artwork, loadArtwork } from './artwork.js'

const number = n => Number(n).toLocaleString('en-GB')
const count = (n,unit) => `${number(n)} ${unit}${n===1?'':'s'}`
const badge = value => `<span class="tag ${value==='Verified'?'green':value==='No match'?'amber':''}">${esc(value)}</span>`
const shown = new Set()

export function reportButton(job) {
  return job.report_id ? button('audio-report','Audio report','file-text','ghost-secondary',`data-id="${esc(job.report_id)}"`) : ''
}

export async function showReport(id) {
  const data = await api('audio-reports/'+id)
  dialog('Audio CD report',`<div class="audio-review">
    <div class="report-result">${icon('music')}<b>${esc(data.summary)}</b></div>
    <select class="form-select" id="report-view" aria-label="Report or CUETools log">
      <option value="">Correction report</option>
      ${data.logs.map((_,i)=>`<option value="${i}">CUETools log · Read ${i+1}</option>`).join('')}
    </select>
    <div id="report-sections">${data.sections.map(section=>`<section class="audio-facts">
      <h3>${esc(section.title)}</h3>
      ${section.rows.map(([key,value])=>`<div><span class="sub">${esc(key)}</span>
        <span>${['AccurateRip','CTDB'].includes(key)?badge(value):key==='Speed check'?`<span class="tag amber">${esc(value)}</span>`:esc(value)}</span></div>`).join('')}
    </section>`).join('')}</div>
    <pre hidden id="audio-log"></pre>
    <p class="form-hint">Accepted means Windows accepted the command. The average includes retries and may differ from the requested speed. AccurateRip checks the audio without changing it. Repeated reads can still share an error. AudioRipCorrectionReport.txt includes the full CUETools log for each read.</p>
    <div class="actions">${button('close','Close','x')}</div>
  </div>`)
  $('#report-view').onchange = e => {
    const index = e.target.value
    $('#report-sections').hidden = index !== ''
    $('#audio-log').hidden = index === ''
    $('#audio-log').textContent = data.logs[index] || ''
  }
}

export function audioStatus(d) {
  if (!d.report_id && !d.album_choice) return ''
  const checks = [['AccurateRip',d.ar],['CTDB',d.ctdb]].filter(([,v])=>v)
  const album = d.album_choice
  const speed = d.state==='running' && d.speed_request
  return `<div class="audio-status">
    ${speed?`<div class="rowline speed-request"><span class="sub">Requested ${esc(speed.target)}</span>
      <span class="tag ${speed.command?'':'amber'}" title="${esc(speed.response)}">${esc(speed.command||'Unavailable')}</span></div>`:''}
    ${checks.map(([key,v])=>`<div class="rowline"><span class="sub">${key}</span>${badge(v)}</div>`).join('')}
    ${album?`<div class="album-pick"><span class="sub">${album.selected==='cue'?'Keeping CUETools tags':album.album?'Tags from '+esc(album.album):number(album.count)+' possible albums'}</span>
      ${button('find-album',album.selected==null?'Find album':'Change album','search','default')}</div>`:''}
    <div class="actions">${reportButton(d)}
    ${d.audio_choice?button('review-audio','Choose version','switch-horizontal','primary'):''}</div></div>`
}

export function offerChoice(drives) {
  const picker = $('#album-picker')
  if ($('#modal').open && picker && !drives.some(d=>d.album_choice?.id===picker.dataset.id)) {
    $('#modal').close()
    notice('Album selection closed. See the audio report for saved tags.')
  }
  if ($('#modal').open) return
  const pending = drives.find(d=>d.audio_choice && !shown.has(d.audio_choice.id))
  if (pending) reviewAudio(pending)
}

export async function findAlbum(d) {
  const choice = d?.album_choice
  if (!choice) return
  const albums = await api('album-choices/'+choice.id)
  if ($('#modal').open) return
  dialog('Find album · Drive '+d.letter,`<div class="audio-review" id="album-picker" data-id="${esc(choice.id)}">
    <p>${albums.length===1 ? 'One release matches this disc. You can use its tags or keep the CUETools tags.' :
      'These releases match the disc ID. Without a selection, RipStation keeps the CUETools tags.'}
      Ripping continues while you choose.</p>
    <input class="form-control" type="search" aria-label="Search matching releases" id="album-query" placeholder="Artist, album, track, year, label or barcode">
    <div class="rowline"><span class="sub" id="album-count" aria-live="polite"></span>
      <button type="button" class="btn btn-default" data-album="cue">Keep CUETools tags</button></div>
    <div id="album-results"></div>
    <p class="danger" role="alert" hidden></p>
    <div class="actions">${button('close','Close','x')}</div>
  </div>`)
  const box = $('#album-picker')
  const query = $('#album-query')
  const normalize = s => s.normalize('NFKD').replace(/\p{M}/gu,'').toLowerCase()
  const list = albums.map((album,i)=>{
    const info = album.extra
    const details = [info.date,album.country,info.publisher,info.catalog_number,info.barcode,'Disc '+album.disc].filter(Boolean).join(' · ')
    const songs = album.tracks.map(t=>[t.artist,t.title].filter(Boolean).join(' · '))
    const title = [album.artist, album.album].filter(Boolean).join(' — ')
    return { terms:normalize([title,details,...songs].join(' ')), html:`<section class="audio-facts search-result ${choice.selected===i?'chosen':''}">
      ${artwork('album',choice.id,album.art && album.release,title)}
      <div class="result-info">
      <h3>${esc(title)}</h3><span class="sub">${esc(details)}</span>
      <details><summary>${count(songs.length,'track')}</summary>
        <ol>${songs.map(t=>`<li>${esc(t)}</li>`).join('')}</ol></details>
      <button type="button" class="btn btn-${choice.selected===i?'default':'primary'}" data-album="${i}">${choice.selected===i?'Selected':'Use this album'}</button>
      </div></section>` }
  })
  const results = $('#album-results')
  query.oninput = () => {
    const words = normalize(query.value.trim()).split(/\s+/)
    const visible = list.filter(entry=>words.every(word=>entry.terms.includes(word)))
    $('#album-count').textContent = count(visible.length,'result')
    results.innerHTML = visible.map(a=>a.html).join('') || '<p class="sub">No matching release. Try another search or keep CUETools tags.</p>'
    results.scrollTop = 0
    loadArtwork(results)
  }
  query.oninput()
  query.focus()
  box.onclick = async event => {
    const btn = event.target.closest('[data-album]')
    if (!btn || box.dataset.busy) return
    box.dataset.busy='1'
    const value = btn.dataset.album
    try {
      await api('album-choice',{id:choice.id, choice:value==='cue'?'cue':Number(value)})
      if (box.isConnected) $('#modal').close()
      notice(value==='cue'?'Keeping CUETools tags':'Album selected for this rip')
    } catch (err) {
      delete box.dataset.busy
      const error = box.querySelector('[role=alert]')
      error.hidden = false
      error.textContent = err.message
    }
  }
}

export function reviewAudio(d) {
  const c = d?.audio_choice
  if (!c) return
  shown.add(c.id)
  dialog('Choose audio version · Drive '+d.letter,`<div class="audio-review">
    <p><b>${esc(d.display_title || d.output_name || d.label)}</b></p>
    <p>The WAVs differ by <b>${count(c.bits,'bit')}</b> across ${count(c.samples,'sample')}. This drive waits until you choose a version or cancel the job.</p>
    <p class="sub">Across all reads, ${count(c.differing,'bit')} differed in ${count(c.differing_samples,'sample')} on ${count(c.tracks,'track')}.</p>
    <div class="version-grid">
      <section class="audio-facts"><h3>Bit majority</h3>
        <p class="sub">Changes from read 1</p>
        <div><span>Samples changed</span><b>${number(c.changed_samples)}</b></div>
        <div><span>Bits changed</span><b>${number(c.changed)}</b></div>
        <div><span>AccurateRip</span>${badge(c.majority_ar)}</div>
        <div><span>CTDB</span>${badge('No match')}</div>
        <button type="button" class="btn btn-primary" data-version="majority">Use bit majority</button>
      </section>
      <section class="audio-facts"><h3>CTDB repair</h3>
        <p class="sub">Changes from bit majority</p>
        <div><span>Samples repaired</span><b>${number(c.samples)}</b></div>
        <div><span>Bits changed</span><b>${number(c.bits)}</b></div>
        <div><span>AccurateRip</span>${badge(c.repaired_ar)}</div>
        <div><span>CTDB</span>${badge('Verified')}</div>
        <button type="button" class="btn btn-primary" data-version="ctdb">Use CTDB repair</button>
      </section>
    </div>
    <p class="form-hint">A sample contains 16 bits from one channel. Each version uses a different starting point. Fewer changes alone do not prove which version is correct.</p>
    <p class="danger" role="alert" hidden></p>
    <div class="actions">${reportButton(d)}${button('close','Decide later','clock')}</div></div>`)
  const buttons = document.querySelectorAll('[data-version]')
  const error = $('#modal [role=alert]')
  for (const btn of buttons) btn.onclick = async () => {
    buttons.forEach(b=>b.disabled=true)
    try {
      await api('audio-choice',{id:c.id, choice:btn.dataset.version})
      if (btn.isConnected) $('#modal').close()
      notice(btn.dataset.version==='ctdb' ? 'CTDB repair selected' : 'Bit majority selected')
    } catch(err) {
      buttons.forEach(b=>b.disabled=false)
      error.hidden = false
      error.textContent = err.message
    }
  }
}
