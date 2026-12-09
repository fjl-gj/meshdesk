import { generateX25519KeyPair, x25519 } from './x25519.js';

const te = new TextEncoder();
const td = new TextDecoder();
const HKDF_INFO = te.encode('meshdesk-e2ee-v1');

export function encodeB64Url(bytes) {
  let bin = '';
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export function decodeB64Url(str) {
  const norm = str.replace(/-/g, '+').replace(/_/g, '/');
  const pad = norm.length % 4 ? '='.repeat(4 - (norm.length % 4)) : '';
  const bin = atob(norm + pad);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function randomHex(byteLen = 12) {
  const buf = new Uint8Array(byteLen);
  crypto.getRandomValues(buf);
  return Array.from(buf, (b) => b.toString(16).padStart(2, '0')).join('');
}

async function hmacSha256(keyBytes, msgBytes) {
  const key = await crypto.subtle.importKey('raw', keyBytes, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await crypto.subtle.sign('HMAC', key, msgBytes));
}

export async function computeProof(sharedKeyB64, message) {
  const mac = await hmacSha256(decodeB64Url(sharedKeyB64), te.encode(message));
  return encodeB64Url(mac);
}

// X25519 ECDH + HKDF-SHA256 (RFC 5869, 32-byte key), identical to Go e2ee.DeriveSharedKey.
export async function preparePairing({ bridgePubB64, pairCode, deviceId }) {
  const kp = generateX25519KeyPair();
  const bridgePub = decodeB64Url(bridgePubB64);
  const sharedSecret = x25519(kp.privateKey, bridgePub);
  const prk = await hmacSha256(te.encode(pairCode), sharedSecret);
  const expandInput = new Uint8Array(HKDF_INFO.length + 1);
  expandInput.set(HKDF_INFO, 0);
  expandInput[HKDF_INFO.length] = 0x01;
  const keyBytes = await hmacSha256(prk, expandInput);
  const sharedKeyB64 = encodeB64Url(keyBytes);
  const proofB64 = await computeProof(sharedKeyB64, `pair:${deviceId}:${pairCode}`);
  return {
    clientPubB64: encodeB64Url(kp.publicKey),
    sharedKeyB64,
    proofB64,
  };
}

export async function encryptJson(sharedKeyB64, payload, aad) {
  const nonce = new Uint8Array(12);
  crypto.getRandomValues(nonce);
  const key = await crypto.subtle.importKey('raw', decodeB64Url(sharedKeyB64), 'AES-GCM', false, ['encrypt']);
  const plain = te.encode(JSON.stringify(payload));
  const ct = new Uint8Array(
    await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce, additionalData: te.encode(aad) }, key, plain),
  );
  return { v: 1, n: encodeB64Url(nonce), c: encodeB64Url(ct) };
}

export async function decryptJson(sharedKeyB64, env, aad) {
  if (!env || env.v !== 1 || !env.n || !env.c) {
    throw new Error('不支持的 E2EE 协议封包');
  }
  const nonce = decodeB64Url(env.n);
  const ct = decodeB64Url(env.c);
  if (nonce.length !== 12 || ct.length < 16) {
    throw new Error('E2EE 密文格式无效');
  }
  const key = await crypto.subtle.importKey('raw', decodeB64Url(sharedKeyB64), 'AES-GCM', false, ['decrypt']);
  const plain = new Uint8Array(
    await crypto.subtle.decrypt({ name: 'AES-GCM', iv: nonce, additionalData: te.encode(aad) }, key, ct),
  );
  return JSON.parse(td.decode(plain));
}

export async function signRequest({ deviceId, sharedKey, method, pathWithQuery, jsonBody = false, sse = false }) {
  const ts = String(Date.now());
  const nonce = randomHex(12);
  const qIdx = pathWithQuery.indexOf('?');
  const barePath = qIdx >= 0 ? pathWithQuery.slice(0, qIdx) : pathWithQuery;
  const sig = await computeProof(sharedKey, `${method}\n${pathWithQuery}\n${ts}\n${nonce}`);
  const headers = {
    Accept: sse ? 'text/event-stream' : 'application/json',
    'X-MeshDesk-Device': deviceId,
    'X-MeshDesk-Ts': ts,
    'X-MeshDesk-Nonce': nonce,
    'X-MeshDesk-Sig': sig,
    'X-MeshDesk-Sig-Ver': '2',
  };
  if (jsonBody) headers['Content-Type'] = 'application/json';
  return { headers, aad: `${deviceId}|${ts}|${method}|${barePath}` };
}

export const VAULT_KDF_ITERS = 210000;

async function deriveVaultKey(passphrase, saltBytes, iterations, usages) {
  const baseKey = await crypto.subtle.importKey('raw', te.encode(String(passphrase || '')), 'PBKDF2', false, ['deriveKey']);
  return crypto.subtle.deriveKey(
    { name: 'PBKDF2', salt: saltBytes, iterations, hash: 'SHA-256' },
    baseKey,
    { name: 'AES-GCM', length: 256 },
    false,
    usages,
  );
}

export async function encryptVault(passphrase, payload, userId, version) {
  if (!passphrase || passphrase.length < 8) throw new Error('同步口令至少需要 8 位字符');
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const nonce = crypto.getRandomValues(new Uint8Array(12));
  const key = await deriveVaultKey(passphrase, salt, VAULT_KDF_ITERS, ['encrypt']);
  const aad = te.encode(`meshdesk-vault-v1|${userId}|${version}`);
  const pt = te.encode(JSON.stringify(payload));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce, additionalData: aad }, key, pt));
  return {
    kdfSalt: encodeB64Url(salt),
    kdfParams: JSON.stringify({ alg: 'PBKDF2-SHA256', iterations: VAULT_KDF_ITERS }),
    nonce: encodeB64Url(nonce),
    ciphertext: encodeB64Url(ct),
  };
}

export async function decryptVault(passphrase, blob, userId) {
  if (!blob || !blob.kdfSalt || !blob.nonce || !blob.ciphertext) throw new Error('云端密钥库格式无效');
  let iters = VAULT_KDF_ITERS;
  try {
    const parsed = JSON.parse(blob.kdfParams || '{}');
    if (Number.isInteger(parsed.iterations) && parsed.iterations >= 100000) iters = parsed.iterations;
  } catch {}
  const salt = decodeB64Url(blob.kdfSalt);
  const nonce = decodeB64Url(blob.nonce);
  const ct = decodeB64Url(blob.ciphertext);
  const key = await deriveVaultKey(passphrase, salt, iters, ['decrypt']);
  const aad = te.encode(`meshdesk-vault-v1|${userId}|${blob.version}`);
  const pt = new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: nonce, additionalData: aad }, key, ct));
  return JSON.parse(td.decode(pt));
}
