import { $, api, button, dialog, esc, icon, notice, rename, sourceLabel } from './app.js'
import { artwork, loadArtwork } from './artwork.js'

export const movieTypes = ['vcd','dvd_video','bluray_video','bluray_3d','bluray_uhd']
const active = job => job?.job_id && (job.queue || (movieTypes.includes(job.kind) && job.state==='running'))

export function movieStatus(job) {
  if (!active(job)) return ''
  const count = job.imdb_matches?.length
  const label = count ? `${count} IMDb ${count===1?'match':'matches'}` : 'IMDb movie search'
  return `<div class="album-pick movie-pick"><span class="sub">${label}</span>
    ${button('find-movie',job.media_title?'Change movie':'Find movie','search','default')}</div>`
}

export function syncMovie(drives) {
  const panel = $('#movie-picker')
  if (!panel || !$('#modal').open) return
  const job = drives.find(d=>d.job_id===panel.dataset.id)
  if (active(job)) panel.sync(job)
  else {
    $('#modal').close()
    notice('Movie selection closed. See History for the saved name.')
  }
}

export function findMovie(job, refresh) {
  if (!active(job)) return
  dialog('Find movie · '+(job.queue?'Jobs':sourceLabel(job.letter)),`<div class="audio-review" id="movie-picker" data-id="${esc(job.job_id)}">
    ${job.queue?`<div class="sub iso-name">Source · ${esc(job.label)}</div>`:''}
    <p>Search applies the first result as Title (Year). You can change it until the rip finishes.</p>
    <form class="actions">
      <input class="form-control" type="search" aria-label="Movie title on IMDb" placeholder="Movie name or Movie name (2024)" maxlength="240" required>
      <button type="submit" class="btn btn-default">${icon('search')}Search IMDb</button>
    </form>
    <div id="movie-count" class="sub" aria-live="polite"></div>
    <div id="movie-results"></div>
    <p class="danger" role="alert" hidden></p>
    <div class="actions">${button('close','Close','x')}
      <button type="button" class="btn btn-default" id="edit-movie-title">${icon('replace')}Edit title</button></div>
  </div>`)
  const panel = $('#movie-picker'), form = panel.querySelector('form'), query = form.querySelector('input')
  const results = $('#movie-results'), count = $('#movie-count'), error = panel.querySelector('[role=alert]')
  let manual = false, previous, items = [], saving = false
  $('#edit-movie-title').onclick = () => rename(job,true,refresh)
  query.value = job.media_title || (/^Disc-[0-9A-F]{10}$/i.test(job.label) ? '' : job.label.replaceAll('_',' '))
  function show(next) {
    items = next
    count.textContent = items.length ? `${items.length} ${items.length===1?'result':'results'} with a release year` :
      manual ? 'No matching movie with a release year. Try another title or edit it manually.' :
      'Enter a movie title to search IMDb. Add the year in parentheses to narrow the results.'
    const selected = items.findIndex(item=>item.name===job.media_title)
    results.innerHTML = items.map((item,i)=>`<section class="audio-facts search-result ${i===selected?'chosen':''}">
      ${artwork('movie',job.job_id,item.poster,item.name)}
      <div class="result-info">
      <h3>${esc(item.name)}</h3>${item.cast?`<span class="sub">${esc(item.cast)}</span>`:''}
      <div class="rowline">${item.id ? `<a class="icon-label" target="_blank" rel="noopener noreferrer" href="https://www.imdb.com/title/${esc(item.id)}/">IMDb · ${esc(item.id)} ${icon('arrow-up-right')}</a>` : '<span></span>'}
        <button type="button" class="btn btn-${i===selected?'default':'primary'}" data-movie="${i}">${i===selected?'Selected':'Use this movie'}</button>
      </div></div></section>`).join('')
    results.scrollTop = 0
    loadArtwork(results)
  }
  panel.sync = next => {
    const key = JSON.stringify([next.imdb_matches,next.media_title])
    if (manual || previous===key) return
    previous = key
    job = next
    show(next.imdb_matches || [])
  }
  panel.sync(job)
  query.select()
  form.onsubmit = async event => {
    event.preventDefault()
    const submit = form.querySelector('button')
    if (submit.disabled || saving) return
    manual = submit.disabled = true
    error.hidden = true
    count.textContent = 'Searching IMDb…'
    results.replaceChildren()
    try {
      const matches = await api('movie-search',{id:job.job_id,query:query.value.trim()})
      if (matches.length) job = {...job, media_title:matches[0].name}
      if (panel.isConnected) show(matches)
      await refresh()
    } catch (e) {
      count.textContent = ''
      error.hidden = false
      error.textContent = e.message
    } finally { submit.disabled = false }
  }
  results.onclick = async event => {
    const btn = event.target.closest('[data-movie]')
    if (!btn || saving) return
    saving = btn.disabled = true
    try {
      const {name} = await api('title',{id:job.job_id,name:items[btn.dataset.movie].name,preview:false})
      if (panel.isConnected) $('#modal').close()
      notice('Name saved for completion · '+name)
      await refresh()
    } catch (e) {
      saving = btn.disabled = false
      error.textContent = e.message
      error.hidden = false
    }
  }
}
