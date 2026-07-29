"use strict";

const fs = require("node:fs");
const {pipeline} = require("node:stream/promises");
const yauzl = require("yauzl");
const yazl = require("yazl");

const CRC32_TABLE = buildCrc32Table();

async function writeZip(filePath, entries) {
  const zip = new yazl.ZipFile();
  for (const entry of entries) {
    zip.addBuffer(Buffer.from(entry.data), entry.name, {
      compress: entry.compress !== false,
      mode: entry.mode ?? 0o100600,
      mtime: new Date("2020-01-01T00:00:00.000Z"),
    });
  }
  zip.end();
  await pipeline(zip.outputStream, fs.createWriteStream(filePath, {flags: "wx"}));
  return filePath;
}

async function writeRawZip(filePath, entries) {
  await fs.promises.writeFile(filePath, buildRawZip(entries), {flag: "wx"});
  return filePath;
}

function buildRawZip(entries) {
  const localParts = [];
  const centralParts = [];
  let localOffset = 0;

  for (const spec of entries) {
    const name = Buffer.isBuffer(spec.name) ? spec.name : Buffer.from(spec.name, "utf8");
    const source = Buffer.from(spec.data || Buffer.alloc(0));
    const compressed = Buffer.from(spec.compressedData || source);
    const flags = spec.flags ?? 0x0800;
    const method = spec.method ?? 0;
    const crc = spec.crc32 ?? crc32(source);
    const centralCrc = spec.centralCrc32 ?? crc;
    const compressedSize = spec.compressedSize ?? compressed.length;
    const uncompressedSize = spec.uncompressedSize ?? source.length;
    const versionMadeBy = spec.versionMadeBy ?? 20;
    const externalAttributes = spec.externalAttributes ?? 0;

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(flags, 6);
    local.writeUInt16LE(method, 8);
    local.writeUInt32LE(crc >>> 0, 14);
    local.writeUInt32LE(compressedSize >>> 0, 18);
    local.writeUInt32LE(uncompressedSize >>> 0, 22);
    local.writeUInt16LE(name.length, 26);
    localParts.push(local, name, compressed);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(versionMadeBy, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(flags, 8);
    central.writeUInt16LE(method, 10);
    central.writeUInt32LE(centralCrc >>> 0, 16);
    central.writeUInt32LE(compressedSize >>> 0, 20);
    central.writeUInt32LE(uncompressedSize >>> 0, 24);
    central.writeUInt16LE(name.length, 28);
    central.writeUInt32LE(externalAttributes >>> 0, 38);
    central.writeUInt32LE(localOffset >>> 0, 42);
    centralParts.push(central, name);

    localOffset += local.length + name.length + compressed.length;
  }

  const centralDirectory = Buffer.concat(centralParts);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(centralDirectory.length, 12);
  end.writeUInt32LE(localOffset, 16);
  return Buffer.concat([...localParts, centralDirectory, end]);
}

async function listEntryNames(filePath) {
  const zip = await yauzl.fromBufferPromise(await fs.promises.readFile(filePath), {
    lazyEntries: true,
    strictFileNames: true,
    validateEntrySizes: true,
  });
  const names = [];
  for await (const entry of zip.eachEntry()) names.push(entry.fileName);
  return names;
}

function crc32(buffer) {
  let value = 0xffffffff;
  for (const byte of buffer) value = CRC32_TABLE[(value ^ byte) & 0xff] ^ (value >>> 8);
  return (value ^ 0xffffffff) >>> 0;
}

function buildCrc32Table() {
  return Array.from({length: 256}, (_, index) => {
    let value = index;
    for (let bit = 0; bit < 8; bit += 1) {
      value = (value & 1) === 1 ? (0xedb88320 ^ (value >>> 1)) : (value >>> 1);
    }
    return value >>> 0;
  });
}

module.exports = {
  buildRawZip,
  crc32,
  listEntryNames,
  writeRawZip,
  writeZip,
};
