const assert=require('node:assert/strict');
const os=require('node:os'),fs=require('node:fs'),path=require('node:path');
const {installerDownloadUrl,downloadSavePath}=require('../src/login-session.cjs');
const api='https://bizerp-gnj.onrender.com/api';

// Tenant installer tickets on the cloud API origin download instead of navigating.
assert.equal(installerDownloadUrl('https://bizerp-gnj.onrender.com/api/app-updates/installer/ticket.abc',api),true);
assert.equal(installerDownloadUrl('https://bizerp-gnj.onrender.com/app-updates/installer/ticket.abc',api),true);
// The public site can mint the same ticket while Desktop signs in through the API host.
assert.equal(installerDownloadUrl('https://www.bizerpsme.shop/api/app-updates/installer/ticket.abc',api,'https://www.bizerpsme.shop'),true);
assert.equal(installerDownloadUrl('https://bizerpsme.shop/api/app-updates/installer/ticket.abc',api),true);
// Everything else keeps the existing origin guard.
assert.equal(installerDownloadUrl('https://bizerp-gnj.onrender.com/api/workspace/app-downloads/desktop',api),false);
assert.equal(installerDownloadUrl('https://bizerp-gnj.onrender.com/api/app-updates/installer/',api),false);
assert.equal(installerDownloadUrl('https://evil.example/api/app-updates/installer/ticket.abc',api),false);
assert.equal(installerDownloadUrl('https://bizerp-gnj.onrender.com/api/app-updates/check',api),false);
assert.equal(installerDownloadUrl('not a url',api),false);

// A download never overwrites an earlier file, and an unsafe server filename is sanitised.
const dir=fs.mkdtempSync(path.join(os.tmpdir(),'installer-download-'));
const name='BusinessERP-Desktop-0.4.28-Setup.exe';
assert.equal(downloadSavePath(dir,name),path.join(dir,name));
fs.writeFileSync(path.join(dir,name),'x');
assert.equal(downloadSavePath(dir,name),path.join(dir,'BusinessERP-Desktop-0.4.28-Setup (1).exe'));
assert.equal(path.basename(downloadSavePath(dir,'../../evil:name.exe')),'evil_name.exe');
assert.equal(path.basename(downloadSavePath(dir,'')),'BusinessERP-installer.exe');
fs.rmSync(dir,{recursive:true,force:true});
console.log('installer download tests passed');
