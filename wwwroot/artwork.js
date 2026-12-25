import { esc, icon } from './app.js'

export function artwork(kind, id, key, title) {
  const movie = kind === 'movie'
  const label = movie ? 'Movie poster' : 'Album cover'
  const src = key ? `/api/artwork/${kind}/${encodeURIComponent(id)}/${encodeURIComponent(key)}` : ''
  return `<span class="search-art ${movie?'poster':'cover'}" title="${label} unavailable">
    ${icon(movie?'video':'disc')}
    ${src ? `<img loading="lazy" decoding="async" data-src="${esc(src)}" alt="${label} · ${esc(title)}">` : ''}
  </span>`
}

// Keep connections free for status and operator commands while artwork
// loads. A missing image leaves the icon and the text selection intact.
export function loadArtwork(list) {
  const images = [...list.querySelectorAll('.search-art img[data-src]')]
  async function next() {
    while (images.length) {
      const img = images.shift()
      if (!img.isConnected || !list.contains(img) || !list.closest('dialog[open]')) return
      img.src = img.dataset.src
      delete img.dataset.src
      try {
        await img.decode()
        img.classList.add('loaded')
        img.parentElement.title = img.alt
      } catch { img.remove() }
    }
  }
  next()
  next()
}
