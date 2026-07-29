import {stat} from "node:fs/promises";
import path from "node:path";
import {
  flipFuses,
  FuseVersion,
  FuseV1Options,
} from "@electron/fuses";

async function main(argv = process.argv.slice(2)) {
  if (argv.length !== 1) {
    throw new Error("usage: node scripts/set-fuses.mjs <FrameTuner.exe>");
  }
  const exePath = path.resolve(argv[0]);
  const metadata = await stat(exePath).catch(() => null);
  if (!metadata || !metadata.isFile()) {
    throw new Error(`Electron executable is missing or not a file: ${exePath}`);
  }
  await flipFuses(exePath, {
    version: FuseVersion.V1,
    [FuseV1Options.RunAsNode]: false,
    [FuseV1Options.EnableCookieEncryption]: true,
    [FuseV1Options.EnableNodeOptionsEnvironmentVariable]: false,
    [FuseV1Options.EnableNodeCliInspectArguments]: false,
    [FuseV1Options.EnableEmbeddedAsarIntegrityValidation]: true,
    [FuseV1Options.OnlyLoadAppFromAsar]: true,
  });
}

main().catch((error) => {
  console.error(error && error.message ? error.message : String(error));
  process.exitCode = 1;
});
