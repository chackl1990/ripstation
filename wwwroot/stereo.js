import { esc } from './app.js'

const codecs = {h264:'H.264', h265:'H.265'}
const presets = {speed:'Speed', balanced:'Balanced', quality:'Quality'}
const layouts = {half:'Half SBS', full:'Full SBS'}
const limits = [0,2,4,6,8,12,16,24,32]
const qualities = {normal:'Normal', high:'High', very_high:'Very high', custom:'Custom'}

function profileKey(name,flat) {
  return flat ? name.replace(/^bd3d_/, 'video2d_') : name
}

export function stereoSummary(cfg, encoders, flat=false) {
  const values = name => cfg[profileKey(name,flat)]
  const encoder = values('bd3d_encoder'), codec = values('bd3d_codec')
  const spec = encoders[encoder]
  const level = spec.levels[codec][values('bd3d_quality')] ?? values(spec.field)
  const compat = encoder==='qsv' && codec==='h265' && values('bd3d_qsv_compat')
  return [flat?'2D':layouts[cfg.sbs], codecs[codec], spec.name, spec.unit+' '+level, presets[values('bd3d_preset')]].join(' · ') + (compat?' · IDR 2 s':'')
}

// Settings, ISO jobs and quality tests use the same controls and startup probes.
export function stereoFields(initial, encoders, series=false, flat=false) {
  const key = name => profileKey(name,flat)
  const select = (name,label,values) => `<label><span class="form-label">${label}</span>
    <select name="${key(name)}" class="form-select">${Object.entries(values).map(([v,text])=>
      `<option value="${esc(v)}" ${initial[key(name)]===v?'selected':''}>${esc(text)}</option>`).join('')}</select></label>`
  const limit = initial[key('bd3d_memory_gb')]
  const names = Object.fromEntries(Object.entries(encoders).map(([key,spec])=>[key,spec.name]))
  const common = `<div class="stereo-fields">
    ${flat ? '' : select('sbs','3D layout',layouts)}
    ${select('bd3d_codec','Codec',codecs)}
    ${select('bd3d_encoder','Video encoder',names)}
    ${select('bd3d_preset','Encoding preset',presets)}
    ${series ? '' : select('bd3d_quality','Quality',qualities) +
      '<label data-level><span class="form-label"></span><input type="number" class="form-control" min="1" max="51" required></label>'}
  </div>
  <div class="sbs-suffix">
    <label><span class="form-label">GPU encode memory limit</span>
      <select class="form-select" name="${key('bd3d_memory_gb')}">
        ${limits.map(n=>`<option value="${n}" ${limit===n?'selected':''}>${n?n+' GB':'Unlimited'}</option>`).join('')}
        <option value="custom" ${limits.includes(limit)?'':'selected'}>Custom</option>
      </select>
    </label>
    <label data-memory-custom hidden><span class="form-label">Custom limit (GB)</span>
      <input class="form-control" type="number" min="1" max="1024" required value="${esc(limit || 8)}"></label>
    <div><p class="form-hint">Limits Windows memory per FFmpeg process when using a GPU encoder. GPU memory is measured separately.</p></div>
  </div>
  <div data-qsv-compat hidden class="mt-2">
    <label class="form-check form-switch"><input class="form-check-input" name="${key('bd3d_qsv_compat')}" type="checkbox" ${initial[key('bd3d_qsv_compat')]?'checked':''}>Intel H.265 compatibility mode</label>
    <p class="form-hint">Request an independent keyframe every 2 seconds and check the start of the saved video. This may increase file size.</p>
  </div>
  <p class="form-hint" data-quality-hint></p>
  <p class="form-hint" data-availability role="status"></p>`
  if (flat) return `<div data-profile="video2d">${common}
    <p class="form-hint">Only the video is compressed. Keep the original frame size and rate. Use H.265 for 10-bit sources. An unsupported profile fails the title.</p></div>`
  return `<div data-profile="bd3d">${common}
  <p class="form-hint">MVC threads · Auto. If a title fails, RipStation tries the next title with the same encoder.</p>
  <div class="sbs-suffix">
    <label><span class="form-label">Half SBS suffix</span>
      <input class="form-control" name="bd3d_half_suffix" value="${esc(initial.bd3d_half_suffix)}" maxlength="24" autocomplete="off" spellcheck="false" placeholder="None"></label>
    <label><span class="form-label">Full SBS suffix</span>
      <input class="form-control" name="bd3d_suffix" value="${esc(initial.bd3d_suffix)}" maxlength="24" autocomplete="off" spellcheck="false" placeholder="None"></label>
    <div><output class="iso-name" data-suffix-preview></output>
      <p class="form-hint">Leave a field blank to omit that suffix.</p></div>
  </div></div>`
}

export function bindStereo(form, initial, encoders, checks, flat=false) {
  const key = name => profileKey(name,flat)
  const panel = form.querySelector(flat?'[data-profile=video2d]':'[data-profile=bd3d]')
  const fields = {sbs:form.elements.sbs}
  for (const name of ['bd3d_codec','bd3d_encoder','bd3d_quality','bd3d_preset','bd3d_qsv_compat','bd3d_memory_gb','bd3d_test','bd3d_half_suffix','bd3d_suffix']) {
    fields[name] = form.elements[key(name)]
  }
  const memory = fields.bd3d_memory_gb
  const customMemory = panel.querySelector('[data-memory-custom] input')
  const input = panel.querySelector('[data-level] input')
  const half = fields.bd3d_half_suffix, full = fields.bd3d_suffix
  function showSuffix() {
    if (flat) return
    const suffix = fields.sbs.value==='half' ? half : full
    const tag = suffix.value.trim()
    const marker = /^[a-z0-9]/i.test(tag) ? '.'+tag : tag
    const example = form.querySelector('#series-levels') ? 'Sample…' : 'Sample'
    panel.querySelector('[data-suffix-preview]').textContent = example+(fields.bd3d_test.checked ? '.TEST' : '_t00')+marker+'.mkv'
  }
  if (!flat) half.oninput = full.oninput = showSuffix
  const custom = Object.fromEntries(Object.values(encoders).map(({field})=>[key(field),initial[key(field)]]))
  if (input) input.oninput = () => { custom[input.name] = input.value }
  let active = false
  function filter() {
    const encoder = fields.bd3d_encoder, codec = fields.bd3d_codec
    const spec = encoders[encoder.value]
    panel.querySelector('[data-qsv-compat]').hidden = encoder.value!=='qsv' || codec.value!=='h265'
    const supported = (spec,format) => checks == null || spec===encoders.cpu ||
      checks[spec.name]?.[format+'_'+(flat?'half':fields.sbs.value)]===true
    // A saved choice can become unavailable after a driver or layout change.
    // Keep its value and require an explicit replacement, never switch to CPU.
    for (const option of encoder.options) {
      option.disabled = option.hidden = !supported(encoders[option.value],codec.value)
    }
    const available = supported(spec,codec.value)
    for (const option of codec.options) option.disabled = option.hidden = !supported(spec,option.value)
    const hint = panel.querySelector('[data-availability]')
    hint.textContent = !available ? spec.name+' · '+codecs[codec.value]+' is unverified for this layout. Choose a ready encoder or check Settings → System.' :
      checks && Object.values(checks).some(row=>Object.keys(row).length<4) ? 'Checking GPU support… Ready encoders appear automatically.' : ''
    hint.hidden = !hint.textContent
    // Unrelated settings must still be savable with the original profile.
    const unchanged = ['bd3d_encoder','bd3d_codec',...(flat?[]:['sbs'])].every(k=>fields[k].value===initial[key(k)])
    encoder.setCustomValidity(active && !available && (form.id!=='config' || !unchanged) ? hint.textContent : '')
    return spec
  }
  const previous = form.syncEncoders
  form.syncEncoders = results => {
    previous?.(results)
    if (JSON.stringify(results)===JSON.stringify(checks)) return
    checks = results
    filter()
  }
  function update(enabled) {
    active = enabled
    customMemory.parentElement.hidden = customMemory.disabled = !enabled || memory.value!=='custom'
    showSuffix()
    const spec = filter()
    if (!input) return spec
    const preset = spec.levels[fields.bd3d_codec.value][fields.bd3d_quality.value]
    input.name = key(spec.field)
    input.disabled = !enabled || preset != null
    input.value = preset ?? custom[input.name]
    panel.querySelector('[data-level] span').textContent = spec.unit
    panel.querySelector('[data-quality-hint]').textContent = 'Choose Custom to edit '+spec.unit+' (1–51). Lower values generally increase quality and file size.'
  }
  function values() {
    const values = Object.fromEntries(Object.entries(custom).map(([key,raw])=>{
      const value = Number(raw)
      return [key, Number.isInteger(value) && value>=1 && value<=51 ? value : initial[key]]
    }))
    const gb = memory.value==='custom' ? Number(customMemory.value) : Number(memory.value)
    values[key('bd3d_memory_gb')] = active ? gb : initial[key('bd3d_memory_gb')]
    values[key('bd3d_encoder')] = fields.bd3d_encoder.value
    values[key('bd3d_codec')] = fields.bd3d_codec.value
    values[key('bd3d_qsv_compat')] = fields.bd3d_qsv_compat.checked
    if (!flat) Object.assign(values,{bd3d_half_suffix:half.value.trim(),bd3d_suffix:full.value.trim()})
    return values
  }
  return {update, values}
}
