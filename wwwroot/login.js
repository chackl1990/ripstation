import { seal } from './secure.js'

const mode = document.body.dataset.mode
const form = document.querySelector('form')
const password = document.querySelector('#password')
const repeat = document.querySelector('#confirm')
const remember = document.querySelector('#remember')
const submit = form.querySelector('button')
const error = document.querySelector('#error')
const setup = mode === 'setup'

document.querySelector('h1').textContent = setup ? 'Set admin password' : mode === 'local' ? 'Setup required' : 'Sign in'
document.querySelector('#login-hint').textContent = setup
  ? 'Choose at least 12 characters. This password protects the entire dashboard and API.'
  : mode === 'local' ? 'Open RipStation on the station PC using 127.0.0.1 to set the admin password first. Then reload this page.'
  : 'Enter the admin password to open this station.'
if (setup) {
  password.autocomplete = 'new-password'
  password.minLength = 12
  repeat.required = true
  repeat.closest('label').hidden = false
  submit.textContent = 'Set password and sign in'
}
form.hidden = mode === 'local'
password.focus()
form.onsubmit = async event => {
  event.preventDefault()
  error.hidden = true
  submit.disabled = true
  try {
    if (setup && password.value !== repeat.value) throw Error('Passwords do not match')
    const response = await fetch('/api/' + mode, {
      method:'POST', headers:{'Content-Type':'application/json','X-RipStation':'1'},
      body:JSON.stringify(await seal(mode,{password:password.value,remember:remember.checked}))
    })
    if (!response.ok) throw Error((await response.json()).error || 'Sign-in failed')
    location.reload()
  } catch (e) {
    error.textContent = e.message
    error.hidden = false
    submit.disabled = false
    password.focus()
  }
}
