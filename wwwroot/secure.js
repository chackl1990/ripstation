// The same local implementation works on LAN HTTP (no crypto.subtle) and HTTPS.
import { x25519, hkdf, sha256, gcm } from './vendor/noble.js'

const utf8 = text => new TextEncoder().encode(text)
const base64 = bytes => btoa(String.fromCharCode(...bytes))
const random = size => crypto.getRandomValues(new Uint8Array(size))

export async function seal(purpose, data) {
  const response = await fetch('/api/secret-key?purpose=' + encodeURIComponent(purpose),
    {cache:'no-store', signal:AbortSignal.timeout(15000)})
  if (response.status === 401) location.reload()
  if (!response.ok) throw Error('Cannot start a secure request. Reload the page and try again.')
  const {id,key} = await response.json()
  const info = utf8('RipStation/v1/' + purpose)
  const secret = random(32), nonce = random(12)
  const plaintext = utf8(JSON.stringify(data))
  let shared, derived
  try {
    shared = x25519.getSharedSecret(secret, Uint8Array.from(atob(key), c=>c.charCodeAt(0)))
    derived = hkdf(sha256, shared, utf8(id), info, 32)
    const sealed = gcm(derived, nonce, info).encrypt(plaintext)
    return {id, key:base64(x25519.getPublicKey(secret)), nonce:base64(nonce), sealed:base64(sealed)}
  } finally {
    secret.fill(0)
    shared?.fill(0)
    derived?.fill(0)
    plaintext.fill(0)
  }
}
