// The upload script's pure parts: build numbers rise and fit CFBundleVersion, and the
// export options target App Store Connect.
import { test } from 'node:test';
import assert from 'node:assert';
import { buildNumber, exportOptions } from '../scripts/testflight-upload.mjs';

test('build numbers rise and fit CFBundleVersion', () => {
  const a = buildNumber(new Date(Date.UTC(2026, 10, 28, 21, 35)));
  const b = buildNumber(new Date(Date.UTC(2026, 10, 28, 21, 36)));
  const c = buildNumber(new Date(Date.UTC(2027, 0, 1, 0, 0)));
  assert.strictEqual(a, '2611282135');
  assert.ok(Number(b) > Number(a) && Number(c) > Number(b));
});

test('export options target App Store Connect', () => {
  assert.match(exportOptions(true), /<key>destination<\/key><string>upload<\/string>/);
  assert.match(exportOptions(false), /<key>destination<\/key><string>export<\/string>/);
  assert.match(exportOptions(true), /<string>app-store-connect<\/string>/);
});
