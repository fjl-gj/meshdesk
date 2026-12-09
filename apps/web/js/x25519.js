// Pure JS RFC 7748 X25519 (BigInt Montgomery ladder) for universal iOS Safari compatibility.
const P = (1n << 255n) - 19n;
const A24 = 121665n;

function mod(a) {
  const r = a % P;
  return r >= 0n ? r : r + P;
}

function modPow(base, exp) {
  let result = 1n;
  let b = mod(base);
  let e = exp;
  while (e > 0n) {
    if (e & 1n) result = (result * b) % P;
    b = (b * b) % P;
    e >>= 1n;
  }
  return result;
}

function decodeLE(bytes) {
  let n = 0n;
  for (let i = bytes.length - 1; i >= 0; i--) {
    n = (n << 8n) | BigInt(bytes[i]);
  }
  return n;
}

function encodeLE(n) {
  const out = new Uint8Array(32);
  let x = mod(n);
  for (let i = 0; i < 32; i++) {
    out[i] = Number(x & 0xffn);
    x >>= 8n;
  }
  return out;
}

function clampScalar(raw) {
  const k = new Uint8Array(raw);
  k[0] &= 248;
  k[31] &= 127;
  k[31] |= 64;
  return decodeLE(k);
}

export function x25519(scalarBytes, uBytes) {
  const k = clampScalar(scalarBytes);
  const uCopy = new Uint8Array(uBytes);
  uCopy[31] &= 127;
  const x1 = mod(decodeLE(uCopy));
  let x2 = 1n, z2 = 0n, x3 = x1, z3 = 1n;
  let swap = 0n;

  for (let t = 254; t >= 0; t--) {
    const kt = (k >> BigInt(t)) & 1n;
    swap ^= kt;
    if (swap) {
      [x2, x3] = [x3, x2];
      [z2, z3] = [z3, z2];
    }
    swap = kt;
    const A = mod(x2 + z2);
    const AA = mod(A * A);
    const B = mod(x2 - z2);
    const BB = mod(B * B);
    const E = mod(AA - BB);
    const C = mod(x3 + z3);
    const D = mod(x3 - z3);
    const DA = mod(D * A);
    const CB = mod(C * B);
    const x3p = mod(DA + CB);
    x3 = mod(x3p * x3p);
    const z3p = mod(DA - CB);
    z3 = mod(x1 * mod(z3p * z3p));
    x2 = mod(AA * BB);
    z2 = mod(E * mod(AA + mod(A24 * E)));
  }
  if (swap) {
    [x2, x3] = [x3, x2];
    [z2, z3] = [z3, z2];
  }
  return encodeLE(mod(x2 * modPow(z2, P - 2n)));
}

export function generateX25519KeyPair() {
  const priv = new Uint8Array(32);
  crypto.getRandomValues(priv);
  const base = new Uint8Array(32);
  base[0] = 9;
  const pub = x25519(priv, base);
  return { privateKey: priv, publicKey: pub };
}
