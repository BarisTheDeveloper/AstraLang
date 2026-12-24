// Make the extension in editors/vscode/ a file VS Code can install, without vsce and
// without a network:   node tools/package_vscode.js [OUTPUT]
//   code --install-extension build\astra-language-VERSION.vsix
'use strict';
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

const ROOT = path.resolve(__dirname, '..');
const EXT = path.join(ROOT, 'editors', 'vscode');
const p = JSON.parse(fs.readFileSync(path.join(EXT, 'package.json'), 'utf8'));
const out = process.argv[2] || path.join(ROOT, 'build', `${p.name}-${p.version}.vsix`);

// what the extension is; tests are not
const files = ['package.json', 'README.md', 'language-configuration.json'];
for (const d of ['src', 'syntaxes']) { for (const n of fs.readdirSync(path.join(EXT, d)).sort()) { files.push(`${d}/${n}`); } }

const xml = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;');
const manifest = `<?xml version="1.0" encoding="utf-8"?>
<PackageManifest Version="2.0.0" xmlns="http://schemas.microsoft.com/developer/vsx-schema/2011">
  <Metadata>
    <Identity Language="en-US" Id="${xml(p.name)}" Version="${xml(p.version)}" Publisher="${xml(p.publisher)}" TargetPlatform="win32-x64"/>
    <DisplayName>${xml(p.displayName)}</DisplayName>
    <Description xml:space="preserve">${xml(p.description)}</Description>
    <Categories>${xml(p.categories.join(','))}</Categories>
    <Properties><Property Id="Microsoft.VisualStudio.Code.Engine" Value="${xml(p.engines.vscode)}"/></Properties>
  </Metadata>
  <Installation><InstallationTarget Id="Microsoft.VisualStudio.Code"/></Installation>
  <Dependencies/>
  <Assets>
    <Asset Type="Microsoft.VisualStudio.Code.Manifest" Path="extension/package.json" Addressable="true"/>
    <Asset Type="Microsoft.VisualStudio.Services.Content.Details" Path="extension/README.md" Addressable="true"/>
  </Assets>
</PackageManifest>
`;
const types = `<?xml version="1.0" encoding="utf-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension=".json" ContentType="application/json"/><Default Extension=".md" ContentType="text/markdown"/><Default Extension=".js" ContentType="application/javascript"/><Default Extension=".vsixmanifest" ContentType="text/xml"/></Types>
`;

// a zip: each file behind a header, then the headers again as a directory. Times are
// fixed, so the same sources make the same file.
const parts = [];
const directory = [];
let at = 0;
function add(name, data) {
  data = Buffer.from(data.toString('utf8').replace(/\r\n/g, '\n'));
  const packed = zlib.deflateRawSync(data, { level: 9 });
  const n = Buffer.from(name);
  const h = Buffer.alloc(26);
  h.writeUInt16LE(20, 0); h.writeUInt16LE(0x800, 2); h.writeUInt16LE(8, 4); h.writeUInt16LE(0, 6); h.writeUInt16LE(0x21, 8);
  h.writeUInt32LE(zlib.crc32(data), 10); h.writeUInt32LE(packed.length, 14); h.writeUInt32LE(data.length, 18); h.writeUInt16LE(n.length, 22);
  parts.push(Buffer.from('PK\x03\x04', 'latin1'), h, n, packed);
  const tail = Buffer.alloc(14);
  tail.writeUInt32LE(at, 10);
  directory.push(Buffer.from('PK\x01\x02\x14\x00', 'latin1'), h, tail, n);
  at += 30 + n.length + packed.length;
}
add('[Content_Types].xml', Buffer.from(types));
add('extension.vsixmanifest', Buffer.from(manifest));
for (const f of files) { add(`extension/${f}`, fs.readFileSync(path.join(EXT, f))); }
const dir = Buffer.concat(directory);
const end = Buffer.alloc(18);
end.writeUInt16LE(files.length + 2, 4); end.writeUInt16LE(files.length + 2, 6); end.writeUInt32LE(dir.length, 8); end.writeUInt32LE(at, 12);
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.writeFileSync(out, Buffer.concat([...parts, dir, Buffer.from('PK\x05\x06', 'latin1'), end]));
console.log(`made ${path.relative(process.cwd(), out)} (${files.length} files)`);
