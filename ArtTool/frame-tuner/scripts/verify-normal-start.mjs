import fs from "node:fs";
import path from "node:path";
import process from "node:process";
import {chromium} from "playwright-core";

function readArgument(name) {
  const indexes = [];
  for (let index = 2; index < process.argv.length; index += 1) {
    if (process.argv[index] === name) indexes.push(index);
  }
  if (indexes.length !== 1) {
    throw new Error(`${name} must be supplied exactly once`);
  }
  const value = process.argv[indexes[0] + 1];
  if (!value || value.startsWith("--")) {
    throw new Error(`${name} requires a value`);
  }
  return value;
}

async function findFrameTunerPage(browser, timeoutMs = 20000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    for (const context of browser.contexts()) {
      for (const page of context.pages()) {
        if (page.url().startsWith("file:")) return page;
      }
    }
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  throw new Error("normal startup did not expose a Frame Tuner page target");
}

const endpoint = readArgument("--endpoint");
const screenshotPath = path.resolve(readArgument("--screenshot"));
const browser = await chromium.connectOverCDP(endpoint, {timeout: 20000});

try {
  const page = await findFrameTunerPage(browser);
  await page.waitForFunction(
    () => Boolean(
      document.readyState === "complete"
      && document.querySelector(".app-shell")
      && globalThis.FrameTunerApp
      && globalThis.FrameTunerApp.instance()
      && document.title.startsWith("Frame Tuner —"),
    ),
    null,
    {timeout: 20000},
  );
  const result = await page.evaluate(() => {
    const errorText = document.querySelector("#error-message")?.textContent?.trim() || "";
    return {
      title: document.title,
      url: location.href,
      ready_state: document.readyState,
      shell_count: document.querySelectorAll(".app-shell").length,
      app_ready: Boolean(
        globalThis.FrameTunerApp
        && globalThis.FrameTunerApp.instance(),
      ),
      background: getComputedStyle(document.body).backgroundColor,
      has_animation_frames: document.body.textContent.includes("动画帧"),
      error_text: errorText,
    };
  });

  if (!result.title.startsWith("Frame Tuner —")) {
    throw new Error(`normal startup title was not initialized: ${result.title}`);
  }
  if (result.ready_state !== "complete"
    || result.shell_count !== 1
    || result.app_ready !== true
    || result.has_animation_frames !== true) {
    throw new Error(`normal startup renderer contract failed: ${JSON.stringify(result)}`);
  }
  if (!result.background
    || result.background === "rgb(255, 255, 255)"
    || result.background === "rgba(0, 0, 0, 0)") {
    throw new Error(`normal startup retained a blank background: ${result.background}`);
  }
  if (result.error_text) {
    throw new Error(`normal startup displayed an application error: ${result.error_text}`);
  }

  await fs.promises.mkdir(path.dirname(screenshotPath), {recursive: true});
  await page.screenshot({path: screenshotPath, fullPage: true});
  process.stdout.write(`${JSON.stringify({
    ok: true,
    ...result,
    screenshot: screenshotPath,
  })}\n`);
} finally {
  await browser.close();
}
