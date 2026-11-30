import { execFileSync, execSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, "..");

const pkg = JSON.parse(fs.readFileSync(path.join(repoRoot, "package.json"), "utf8"));
const version = pkg.version || "1.0.0";
const koffiVersion = JSON.parse(
  fs.readFileSync(path.join(repoRoot, "node_modules", "koffi", "package.json"), "utf8"),
).version;

const releaseDir = path.join(repoRoot, "electron-release");
const zipDir = path.join(repoRoot, "release-zips");
fs.mkdirSync(zipDir, { recursive: true });

function run(cmd, opts = {}) {
  console.log(`\n▸ ${cmd}`);
  execSync(cmd, { cwd: repoRoot, stdio: "inherit", ...opts });
}

function ensureTargetKoffiPrebuild(appResourcesDir, platformPkgName) {
  const koromixDir = path.join(appResourcesDir, "node_modules", "@koromix");
  const targetDir = path.join(koromixDir, platformPkgName);
  if (fs.existsSync(targetDir)) return;

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "koffi-pack-"));
  try {
    console.log(`▸ Fetching @koromix/${platformPkgName}@${koffiVersion} prebuild for cross-package...`);
    const tgzName = execFileSync(
      "npm",
      ["pack", `@koromix/${platformPkgName}@${koffiVersion}`, "--silent"],
      { cwd: tmpDir, encoding: "utf8" },
    )
      .trim()
      .split(/\r?\n/)
      .pop();
    if (!tgzName) throw new Error(`Failed to download @koromix/${platformPkgName}`);
    fs.mkdirSync(targetDir, { recursive: true });
    execFileSync("tar", ["-xzf", path.join(tmpDir, tgzName), "-C", targetDir, "--strip-components=1"], {
      stdio: "inherit",
    });
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

function zipAppBundleMac(appPath, outZipPath) {
  fs.rmSync(outZipPath, { force: true });
  // ditto preserves macOS .app symlinks & resource forks cleanly
  execFileSync("ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", appPath, outZipPath], {
    stdio: "inherit",
  });
}

function zipFolder(folderPath, outZipPath) {
  fs.rmSync(outZipPath, { force: true });
  const parent = path.dirname(folderPath);
  const name = path.basename(folderPath);
  if (process.platform === "darwin") {
    execFileSync("ditto", ["-c", "-k", "--keepParent", folderPath, outZipPath], {
      stdio: "inherit",
    });
  } else {
    execFileSync("zip", ["-r", "-y", "-q", outZipPath, name], { cwd: parent, stdio: "inherit" });
  }
}

// 1. macOS Native Swift Build + Zip
if (process.platform === "darwin") {
  run("chmod +x macos-native/build-app.sh && ./macos-native/build-app.sh");
  const nativeApp = path.join(repoRoot, "macos-native", "build", "Puppet Studio.app");
  const nativeZip = path.join(zipDir, `Puppet-Studio-v${version}-macOS-Native.zip`);
  zipAppBundleMac(nativeApp, nativeZip);
}

// 2. Clean previous Electron output & build Windows + macOS Electron targets
try {
  if (process.platform === "darwin") {
    execSync('osascript -e \'tell application "Puppet Studio" to quit\' 2>/dev/null || true');
  }
} catch {
  // ignore if app is not open
}
fs.rmSync(releaseDir, { recursive: true, force: true });

if (process.platform === "darwin") {
  run("npm run package:mac");
  const macElectronApp = path.join(releaseDir, "Puppet Studio-darwin-arm64", "Puppet Studio.app");
  ensureTargetKoffiPrebuild(path.join(macElectronApp, "Contents", "Resources", "app"), "koffi-darwin-arm64");
  zipAppBundleMac(macElectronApp, path.join(zipDir, `Puppet-Studio-v${version}-macOS-Electron-arm64.zip`));
}

run("npm run package:win");
const winDir = path.join(releaseDir, "Puppet Studio-win32-x64");
ensureTargetKoffiPrebuild(path.join(winDir, "resources", "app"), "koffi-win32-x64");
// Remove non-Windows koffi prebuilds so the Windows zip stays slim & clean
const winKoromixDir = path.join(winDir, "resources", "app", "node_modules", "@koromix");
if (fs.existsSync(winKoromixDir)) {
  for (const entry of fs.readdirSync(winKoromixDir)) {
    if (entry !== "koffi-win32-x64") {
      fs.rmSync(path.join(winKoromixDir, entry), { recursive: true, force: true });
    }
  }
}
zipFolder(winDir, path.join(zipDir, `Puppet-Studio-v${version}-Windows-PC-x64.zip`));

console.log(`\n✓ Release archives ready in ${zipDir}:`);
for (const f of fs.readdirSync(zipDir).sort()) {
  const st = fs.statSync(path.join(zipDir, f));
  console.log(`  - ${f} (${(st.size / (1024 * 1024)).toFixed(1)} MB)`);
}
