import { $, api, esc, icon } from './app.js'

const kind = lossless => lossless ? 'Lossless' : 'Lossy'
const db = (value, digits=1) => value == null ? '−∞' : value.toFixed(digits).replace('-', '−')
const bytes = n => (n / 1048576).toFixed(2) + ' MiB'

export function encoderPanel(selected, formats) {
  const group = lossless => `<optgroup label="${kind(lossless)}">${Object.entries(formats)
    .filter(([,f])=>f.lossless === lossless)
    .map(([id,f])=>`<option value="${id}" ${id===selected?'selected':''}>${esc(f.name)} (.${f.ext})</option>`).join('')}</optgroup>`
  return `<div class="encoder">
    <div class="encoder-controls">
      <label><span class="form-label">Audio output format</span>
        <select name="format" class="form-select">${group(true)}${group(false)}</select></label>
      <div id="encoder-options"></div>
      <button type="button" class="btn btn-primary" id="audio-test">${icon('activity')}Test</button>
    </div>
    <div class="encoder-hint"><span id="format-kind"></span><span class="sub" id="format-description"></span></div>
    <div class="sub">Test the current settings with normaliced_noise_5s.wav (5 s, mono on both channels) without saving or reading a disc.</div>
    <div id="test-state" role="status" hidden></div>
    <div id="test-result" hidden></div>
  </div>`
}

function description(id, options) {
  switch (id) {
    case 'wav': case 'aiff': return 'Uncompressed PCM · 44.1 kHz, 16-bit stereo'
    case 'flac': case 'alac': case 'wavpack': return 'Higher compression can save space and takes more time. The audio stays identical.'
    case 'mp3': return options.mp3_mode==='vbr' ? 'V0 gives the highest quality. V9 gives the smallest files. Choose Constant (CBR) to set a bitrate.' : 'A fixed bitrate keeps file sizes predictable.'
    case 'aac': return 'AAC-LC in an M4A file. The bitrate is a target average.'
    case 'opus': return 'Opus uses 48 kHz. The test converts the result back to 44.1 kHz.'
    case 'vorbis': return 'Higher values give better quality and larger files.'
    case 'wma': return 'Windows Media Audio 2 for older players.'
  }
}

export function bindEncoder(saved, formats) {
  const options = {...saved}
  const format = $('[name=format]'), controls = $('#encoder-options'), badge = $('#format-kind')
  const button = $('#audio-test'), state = $('#test-state'), result = $('#test-result')
  let tested, observer
  const selected = ()=>JSON.stringify([format.value, ...Object.entries(formats[format.value].fields)
    .filter(([,f])=>!f.mode || f.mode===options.mp3_mode).map(([id])=>options[id])])
  function showFields() {
    const spec = formats[format.value]
    controls.innerHTML = Object.entries(spec.fields).map(([id,f])=>{
      if (f.mode && f.mode!==options.mp3_mode) return ''
      return `<label><span class="form-label">${esc(f.label)}</span><select class="form-select" name="${id}">
        ${f.values.map((value,i)=>`<option value="${value}" ${value===options[id]?'selected':''}>${esc(f.labels?.[i] ?? value+(f.unit || ''))}</option>`).join('')}
      </select></label>`
    }).join('')
    badge.textContent = kind(spec.lossless)
    badge.className = 'tag '+(spec.lossless ? 'green' : 'amber')
    $('#format-description').textContent = description(format.value,options)
    checkChanged()
  }
  function checkChanged() {
    if (tested && !button.disabled) {
      state.hidden = selected()===tested
      state.className = 'sub'
      state.textContent = 'Settings changed. Test again to update the result below.'
    }
  }
  format.onchange = showFields
  controls.onchange = e => {
    const key=e.target.name
    options[key]=typeof options[key]==='number' ? Number(e.target.value) : e.target.value
    if (key==='mp3_mode') {
      showFields()
      controls.querySelector('[name=mp3_mode]').focus()
    } else checkChanged()
  }
  showFields()
  button.onclick = async()=>{
    const request = selected()
    button.disabled = true
    state.hidden = false
    state.className = 'icon-label sub'
    state.innerHTML = '<span class="spinner-border spinner-border-sm"></span>Encoding, decoding and comparing both spectra…'
    result.hidden = true
    observer?.disconnect()
    tested = null
    try {
      const data = await api('audio-test',{format:format.value, audio_options:options})
      if (!button.isConnected) return
      result.innerHTML = comparison(data)
      result.hidden = false
      observer = spectrum(result, data)
      tested = request
    } catch (e) {
      state.className = 'danger'
      state.textContent = e.message
    } finally {
      button.disabled = false
      checkChanged()
    }
  }
  return options
}

function comparison(data) {
  const metric = (label,value,unit='dBFS')=>`<div><span class="sub">${label}</span><b>${value} <small>${unit}</small></b></div>`
  const verdict = data.exact ? 'Bit-exact' : data.silent ? 'Level difference only' : data.lossless ? 'Unexpected difference' : 'Lossy'
  const gain = (data.gain_db > 0 ? '+' : '') + db(data.gain_db, 4)
  return `<div class="test-summary">
    <div class="rowline"><b>${esc(data.name)} · ${esc(data.settings)}</b>
      <span class="tag ${data.exact?'green':'amber'}">${verdict}</span></div>
    <div class="sub">Stereo PCM ${bytes(data.input_bytes)} · Encoded ${bytes(data.bytes)} · ${Math.round(data.bytes*8/(data.duration*1000))} kb/s including container</div>
    <div class="sub">Original RMS ${db(data.reference, 3)} dBFS · Decoded RMS ${db(data.decoded, 3)} dBFS · Applied gain ${gain} dB</div>
  </div>
  <div class="rowline chart-heading"><b>Difference after RMS matching</b><span class="sub">100 ms RMS windows</span></div>
  <div class="difference-metrics">
    ${metric('Min RMS',db(data.min))}${metric('Max RMS',db(data.max))}${metric('Avg RMS',db(data.avg))}
    ${metric('Peak',db(data.peak))}${metric('Signal / error',data.separation==null?'+∞':db(data.separation),'dB')}
  </div>
  <div class="rowline chart-heading"><b>Original and difference</b><span class="sub">1/12-octave smoothing</span></div>
  <div class="spectrum" role="slider" aria-label="Inspect frequency band in Hz" tabindex="0" aria-valuemin="20" aria-valuemax="20000"></div>
  <div class="spectrum-values"><b data-hz></b><span class="source-band">Original <b></b></span><span class="error-band">Difference <b></b></span></div>
  <p class="form-hint">${data.exact ? `All ${data.frames.toLocaleString('en-US')} stereo frames match before level adjustment. The difference is digital silence (−∞ dBFS), so only the original curve is visible.` :
    data.silent ? 'The decoded level differed. After RMS matching the difference is digital silence (−∞ dBFS).' :
    'A lower difference curve means a smaller error in that band. The residual includes removed sound and added artifacts. It does not predict audibility.'}</p>
  <details class="measurement"><summary>How this test works</summary>
    <p>The creator of normaliced_noise_5s.wav overlaid more than 17,000 songs, measured the combined spectrum in 1/12-octave bands and digitally generated noise to match that spectrum. According to the creator, the noise contains no copyrighted material.</p>
    <p>RipStation copies the five seconds of mono noise (${bytes(data.source_bytes)}, 44,100 Hz, 16 bit) to both stereo channels. Music with distinct left and right channels can give different results.</p>
    <p>FFmpeg encodes with your settings and decodes to 44.1 kHz stereo Float64 PCM. RipStation aligns the signals, skips ${data.delay} leading and ${data.padding} trailing frames, then checks for a bit-exact match.</p>
    <p>RipStation divides the original RMS by the decoded RMS over all five seconds. It multiplies both decoded channels by that same factor and subtracts each adjusted sample from the original in Float64. Only the measurements reach the browser.</p>
    <p>Min and max are the quietest and loudest of ${data.windows} complete 100 ms RMS windows. Avg is the RMS over all samples on both channels. Peak is the largest absolute sample difference. Signal / error compares the original RMS with the difference RMS in dB. Higher is better.</p>
    <p>Both curves use the same scale. The test averages power from overlapping 131,072-point FFTs with a Hann window across both channels and sums the power within 1/24 octave on either side of each frequency. The vertical scale shows RMS per band in dBFS. The horizontal axis is logarithmic from 20 Hz to 20 kHz.</p>
    <p>RipStation removes the temporary files after each test.</p>
  </details>`
}

// Keep labels at their native text size, even on narrow screens. The two
// series always use one dBFS scale and the same base-10 frequency mapping.
function spectrum(result, data) {
  const box=result.querySelector('.spectrum')
  const {frequencies,original,difference}=data
  const levels=original.concat(difference).filter(Number.isFinite)
  const high=Math.ceil((Math.max(...levels)+4)/10)*10
  const low=Math.min(high-40,Math.floor((Math.min(...levels)-5)/10)*10)
  let index=frequencies.findIndex(f=>f>=1000), width
  const left=42, top=24, bottom=222
  const x=f=>left+(width-left-16)*Math.log10(f/20)/3
  const y=v=>top+(bottom-top)*(high-v)/(high-low)
  function inspect(i) {
    index=Math.max(0, Math.min(i,frequencies.length-1))
    const f=frequencies[index]
    const label=(f<100?f.toFixed(1):Math.round(f))+' Hz'
    const a=db(original[index])+' dBFS', b=db(difference[index])+' dBFS'
    result.querySelector('[data-hz]').textContent=label
    result.querySelector('.source-band b').textContent=a
    result.querySelector('.error-band b').textContent=b
    box.setAttribute('aria-valuenow',f)
    box.setAttribute('aria-valuetext',`${label}, original ${a}, difference ${b}`)
    box.querySelector('.cursor').setAttribute('transform',`translate(${x(f)} 0)`)
    for (const [k,v] of [['original',original[index]],['difference',difference[index]]]) {
      const dot=box.querySelector('circle.'+k)
      dot.setAttribute('visibility',v==null?'hidden':'visible')
      if (v!=null) dot.setAttribute('cy',y(v))
    }
  }
  function draw() {
    width=box.clientWidth
    if (!width) return
    const ticks=width<460?[20,100,1000,5000,20000]:[20,50,100,200,500,1000,2000,5000,10000,20000]
    const labels=ticks.map(f=>`<path d="M${x(f)} ${top}V${bottom}"/><text x="${x(f)}" y="241" text-anchor="middle">${f>=1000?f/1000+'k':f}</text>`)
    const step=10*Math.ceil((high-low)/70)
    for (let v=high;v>=low;v-=step) labels.push(`<path d="M${left} ${y(v)}H${width-16}"/><text x="34" y="${y(v)+4}" text-anchor="end">${v}</text>`)
    const line=(values,cls)=>`<polyline class="${cls}" points="${values.map((v,i)=>v==null?'':x(frequencies[i]).toFixed(2)+','+y(v).toFixed(2)).join(' ')}"/>`
    box.innerHTML=`<svg width="${width}" height="266" aria-hidden="true">
      <g class="grid">${labels.join('')}<text x="3" y="13">dBFS</text><text x="${(left+width-16)/2}" y="261" text-anchor="middle">Frequency (Hz) · log₁₀</text></g>
      ${line(original,'original')}${data.silent?'':line(difference,'difference')}
      <g class="cursor"><path d="M0 ${top}V${bottom}"/><circle class="original" r="4"/><circle class="difference" r="4"/></g>
    </svg>`
    inspect(index)
  }
  box.onpointermove=box.onpointerdown=e=>{
    const position=(e.clientX-box.getBoundingClientRect().left-left)/(width-left-16)
    inspect(Math.round(position*(frequencies.length-1)))
  }
  box.onkeydown=e=>{
    const moves={ArrowLeft:index-1, ArrowRight:index+1, ArrowDown:index-1, ArrowUp:index+1, Home:0, End:frequencies.length-1}
    if (Object.hasOwn(moves,e.key)) { e.preventDefault(); inspect(moves[e.key]) }
  }
  draw()
  const observer=new ResizeObserver(()=>box.isConnected ? draw() : observer.disconnect())
  observer.observe(box)
  return observer
}
