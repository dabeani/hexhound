// Archives HexHound and uploads it to App Store Connect for TestFlight.
//
//   node scripts/testflight-upload.mjs            archive + upload
//   node scripts/testflight-upload.mjs --export   archive + write the signed .ipa to build/export only
//   node scripts/testflight-upload.mjs --tv       the same for the Apple TV app (scheme HexHoundTV);
//                                                 it lands in the same app record, platform tvOS
//
// Prerequisites (once): Xcode signed in to the developer account of team YU2Z29VEKY, XcodeGen,
// and an app record in App Store Connect with bundle ID at.1tld.hexhound.
//
// Auth: by default the Apple account signed in to Xcode. For CI or a Mac without that login,
// set an App Store Connect API key instead (Users and Access › Integrations › Keys):
//   ASC_KEY_PATH=/path/AuthKey_XXXX.p8  ASC_KEY_ID=XXXX  ASC_ISSUER_ID=uuid
//
// Version: MARKETING_VERSION in project.yml. Build number: the UTC time as YYMMDDHHmm, set
// per upload, so every upload is higher than the last and TestFlight never refuses one as a
// duplicate. Signing is automatic (-allowProvisioningUpdates creates what is missing).
import { execFileSync } from 'node:child_process';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const ios = root;
const build = join(ios, 'build');
const TEAM = 'YU2Z29VEKY';

// buildNumber: YYMMDDHHmm in UTC — monotonic, fits CFBundleVersion, readable in TestFlight.
export function buildNumber(d = new Date()) {
  const p = (n) => String(n).padStart(2, '0');
  return String(d.getUTCFullYear() % 100) + p(d.getUTCMonth() + 1) + p(d.getUTCDate()) + p(d.getUTCHours()) + p(d.getUTCMinutes());
}

export function exportOptions(upload) {
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>${upload ? 'upload' : 'export'}</string>
<key>teamID</key><string>${TEAM}</string>
<key>signingStyle</key><string>automatic</string>
<key>uploadSymbols</key><true/>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
`;
}

function authArgs() {
  const { ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID } = process.env;
  if (!ASC_KEY_PATH) return [];
  if (!ASC_KEY_ID || !ASC_ISSUER_ID) throw new Error('ASC_KEY_PATH needs ASC_KEY_ID and ASC_ISSUER_ID too');
  return ['-authenticationKeyPath', ASC_KEY_PATH, '-authenticationKeyID', ASC_KEY_ID, '-authenticationKeyIssuerID', ASC_ISSUER_ID];
}

function run(cmd, args, cwd = ios) {
  console.log('$ ' + cmd + ' ' + args.join(' '));
  execFileSync(cmd, args, { cwd, stdio: 'inherit' });
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const upload = !process.argv.includes('--export');
  const tv = process.argv.includes('--tv');
  const bn = buildNumber();
  const archive = join(build, tv ? 'HexHoundTV.xcarchive' : 'HexHound.xcarchive');
  const exportDir = join(build, tv ? 'export-tv' : 'export');
  rmSync(archive, { recursive: true, force: true });
  mkdirSync(build, { recursive: true });

  run('python3', ['l10n/build.py']);
  run('xcodegen', ['generate', '-q']);
  run('xcodebuild', ['-project', 'HexHound.xcodeproj', '-scheme', tv ? 'HexHoundTV' : 'HexHound', '-configuration', 'Release',
    '-destination', tv ? 'generic/platform=tvOS' : 'generic/platform=iOS', '-archivePath', archive, '-allowProvisioningUpdates', ...authArgs(),
    'CURRENT_PROJECT_VERSION=' + bn, 'archive', '-quiet']);

  const opts = join(build, 'ExportOptions.plist');
  writeFileSync(opts, exportOptions(upload));
  run('xcodebuild', ['-exportArchive', '-archivePath', archive, '-exportPath', exportDir,
    '-exportOptionsPlist', opts, '-allowProvisioningUpdates', ...authArgs()]);

  console.log(upload
    ? `\nUploaded build ${bn}. It appears in App Store Connect › TestFlight after processing (usually 5–30 min).`
    : `\nWrote ${exportDir}/HexHound.ipa (build ${bn}).`);
}
