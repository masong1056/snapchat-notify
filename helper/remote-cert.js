"use strict";

// Self-signed ECDSA P-256 server certificate built with Node built-ins only.
// Node's crypto module can sign and parse X.509 but cannot create it, so this writes the small
// DER structure by hand. Clients pin the SHA-256 fingerprint at pairing, so the certificate does
// not need to chain to any public authority.

const crypto = require("node:crypto");

const length = (size) => {
  if (size < 0x80) return Buffer.from([size]);
  const bytes = [];
  for (let value = size; value > 0; value = Math.floor(value / 256)) bytes.unshift(value & 0xff);
  return Buffer.from([0x80 | bytes.length, ...bytes]);
};
const der = (tag, ...parts) => {
  const body = Buffer.concat(parts);
  return Buffer.concat([Buffer.from([tag]), length(body.length), body]);
};
const sequence = (...parts) => der(0x30, ...parts);
const set = (...parts) => der(0x31, ...parts);
const integer = (bytes) => {
  let value = Buffer.from(bytes);
  while (value.length > 1 && value[0] === 0 && value[1] < 0x80) value = value.subarray(1);
  return der(0x02, value[0] >= 0x80 ? Buffer.concat([Buffer.from([0]), value]) : value);
};
const oid = (text) => {
  const numbers = text.split(".").map(Number);
  const bytes = [numbers[0] * 40 + numbers[1]];
  for (const number of numbers.slice(2)) {
    const chunk = [number & 0x7f];
    for (let rest = Math.floor(number / 128); rest > 0; rest = Math.floor(rest / 128)) chunk.unshift((rest & 0x7f) | 0x80);
    bytes.push(...chunk);
  }
  return der(0x06, Buffer.from(bytes));
};
const utcTime = (date) => {
  const pad = (value) => String(value).padStart(2, "0");
  return der(0x17, Buffer.from(`${pad(date.getUTCFullYear() % 100)}${pad(date.getUTCMonth() + 1)}${pad(date.getUTCDate())}` +
    `${pad(date.getUTCHours())}${pad(date.getUTCMinutes())}${pad(date.getUTCSeconds())}Z`));
};

const SIGNATURE_ALGORITHM = sequence(oid("1.2.840.10045.4.3.2"));

function name(commonName) {
  return sequence(set(sequence(oid("2.5.4.3"), der(0x0c, Buffer.from(commonName)))));
}

function extension(id, critical, value) {
  return sequence(oid(id), ...(critical ? [der(0x01, Buffer.from([0xff]))] : []), der(0x04, value));
}

function createServerIdentity({ commonName = "Snapchat Notify Remote", years = 10, now = new Date() } = {}) {
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const notBefore = new Date(now.getTime() - 5 * 60 * 1000);
  const notAfter = new Date(Date.UTC(now.getUTCFullYear() + years, now.getUTCMonth(), now.getUTCDate()));
  const serial = crypto.randomBytes(16);
  serial[0] &= 0x7f;
  const extensions = der(0xa3, sequence(
    extension("2.5.29.19", true, sequence()), // basicConstraints: not a CA
    extension("2.5.29.15", true, der(0x03, Buffer.from([0x07, 0x80]))), // keyUsage: digitalSignature
    extension("2.5.29.37", false, sequence(oid("1.3.6.1.5.5.7.3.1"))) // extKeyUsage: serverAuth
  ));
  const tbs = sequence(
    der(0xa0, integer(Buffer.from([2]))), integer(serial), SIGNATURE_ALGORITHM,
    name(commonName), sequence(utcTime(notBefore), utcTime(notAfter)), name(commonName),
    Buffer.from(publicKey.export({ type: "spki", format: "der" })), extensions
  );
  const signature = crypto.sign("sha256", tbs, privateKey);
  const certificate = sequence(tbs, SIGNATURE_ALGORITHM, der(0x03, Buffer.concat([Buffer.from([0]), signature])));
  const b64 = certificate.toString("base64").match(/.{1,64}/g).join("\n");
  return {
    certPem: `-----BEGIN CERTIFICATE-----\n${b64}\n-----END CERTIFICATE-----\n`,
    keyPem: privateKey.export({ type: "pkcs8", format: "pem" })
  };
}

const fingerprintOfDer = (derBytes) => crypto.createHash("sha256").update(derBytes).digest("hex");

function fingerprintOfPem(certPem) {
  return fingerprintOfDer(new crypto.X509Certificate(certPem).raw);
}

// Six groups of four hex characters: short enough to compare by eye.
const shortFingerprint = (fingerprint) => fingerprint.slice(0, 24).match(/.{4}/g).join(" ");

module.exports = { createServerIdentity, fingerprintOfPem, fingerprintOfDer, shortFingerprint };
