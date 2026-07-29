"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const {spawn: defaultSpawn} = require("node:child_process");

const PROTOCOL_VERSION = 1;
const JOB_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;

class WorkerClient {
  constructor({
    app,
    spawn = defaultSpawn,
    execPath = process.execPath,
    workerScript = path.resolve(__dirname, "..", "..", "worker", "main.py"),
    timeoutMs = 120000,
    terminationGraceMs = 5000,
    terminate = terminateProcessTree,
    onProgress = () => {},
    fsImpl = fs,
  } = {}) {
    if (!app || typeof app.getPath !== "function") throw new TypeError("app is required");
    this.app = app;
    this.spawn = spawn;
    this.execPath = execPath;
    this.workerScript = workerScript;
    this.timeoutMs = timeoutMs;
    this.terminationGraceMs = terminationGraceMs;
    this.terminate = terminate;
    this.onProgress = onProgress;
    this.fs = fsImpl;
    this.jobs = new Map();
    this.controls = new Map();
    this.preparingJobs = new Set();
  }

  command() {
    if (this.app.isPackaged) {
      return {
        executable: path.join(path.dirname(this.execPath), "FrameTunerWorker.exe"),
        prefix: [],
      };
    }
    return {executable: "python", prefix: [this.workerScript]};
  }

  getJob(jobId) {
    if (typeof jobId !== "string" || !JOB_ID.test(jobId)) return null;
    const job = this.jobs.get(jobId);
    return job ? structuredClone(job) : null;
  }

  async cancel(jobId) {
    if (typeof jobId !== "string" || !JOB_ID.test(jobId)) {
      return {accepted: false, status: "missing"};
    }
    const control = this.controls.get(jobId);
    if (!control || control.settled) {
      const job = this.jobs.get(jobId);
      if (job && ["completed", "failed", "canceled"].includes(job.status)) {
        return {accepted: false, status: "finished"};
      }
      return {accepted: false, status: "missing"};
    }
    control.canceled = true;
    if (control.child) {
      this.#terminate(control);
      await this.#awaitTermination(control);
    }
    return {accepted: true, status: "canceling"};
  }

  async writePreparedFile(jobDir, relativePath, bytes) {
    const root = path.resolve(jobDir);
    if (!this.preparingJobs.has(root)) {
      throw new Error("prepared files can only be written during prepareJob");
    }
    if (typeof relativePath !== "string" || relativePath.length === 0 || path.isAbsolute(relativePath)) {
      throw new Error("prepared file must stay inside job directory");
    }
    const target = path.resolve(root, relativePath);
    if (target !== root && !target.startsWith(`${root}${path.sep}`)) {
      throw new Error("prepared file must stay inside job directory");
    }
    let current = root;
    const parentParts = path.relative(root, path.dirname(target)).split(path.sep).filter(Boolean);
    for (const part of parentParts) {
      current = path.join(current, part);
      const metadata = await this.fs.promises.lstat(current).catch(() => null);
      if (metadata && (metadata.isSymbolicLink() || !metadata.isDirectory())) {
        throw new Error("prepared file must stay inside job directory");
      }
    }
    await this.fs.promises.mkdir(path.dirname(target), {recursive: true});
    const [realRoot, realParent] = await Promise.all([
      this.fs.promises.realpath(root),
      this.fs.promises.realpath(path.dirname(target)),
    ]);
    if (realParent !== realRoot && !realParent.startsWith(`${realRoot}${path.sep}`)) {
      throw new Error("prepared file must stay inside job directory");
    }
    let handle;
    let created = false;
    try {
      handle = await this.fs.promises.open(target, "wx", 0o600);
      created = true;
      const before = await handle.stat();
      if (!before.isFile() || before.nlink !== 1) {
        throw new Error("prepared file must be a new single-link regular file");
      }
      await handle.writeFile(bytes);
      await handle.sync();
      const after = await handle.stat();
      if (!after.isFile() || after.nlink !== 1) {
        throw new Error("prepared file hardlink risk detected");
      }
    } catch (error) {
      if (handle) await handle.close().catch(() => {});
      if (created) await this.fs.promises.rm(target, {force: true}).catch(() => {});
      if (error && error.code === "EEXIST") {
        throw new Error("prepared file target already exists");
      }
      throw error;
    }
    await handle.close();
    return target;
  }

  async run(command, payloadOrFactory, {
    prepareJob = null,
    consumeJob = null,
    timeoutMs = this.timeoutMs,
  } = {}) {
    if (typeof command !== "string" || command.length === 0) throw new TypeError("command is required");
    const jobId = crypto.randomUUID();
    const jobsRoot = path.join(this.app.getPath("temp"), "HeroDefenseFrameTuner");
    const jobDir = path.join(jobsRoot, jobId);
    const requestPath = path.join(jobDir, "request.json");
    const responsePath = path.join(jobDir, "response.json");
    await this.fs.promises.mkdir(jobDir, {recursive: true});
    const control = {
      jobId,
      jobDir,
      child: null,
      canceled: false,
      settled: false,
      terminatePromise: null,
    };
    this.controls.set(jobId, control);
    this.jobs.set(jobId, {jobId, status: "preparing"});
    this.#publishProgress({
      jobId,
      phase: "starting",
      current: 0,
      total: 1,
      message: "",
    });
    let child = null;
    let childClosed = true;
    let lateClose = null;
    let stderrTail = "";
    try {
      this.#throwIfCanceled(control);
      if (prepareJob) {
        const preparingRoot = path.resolve(jobDir);
        this.preparingJobs.add(preparingRoot);
        try {
          await prepareJob(jobDir, this);
        } finally {
          this.preparingJobs.delete(preparingRoot);
        }
      }
      this.#throwIfCanceled(control);
      const payload = typeof payloadOrFactory === "function"
        ? await payloadOrFactory(jobDir)
        : payloadOrFactory;
      this.#throwIfCanceled(control);
      const request = {
        protocol_version: PROTOCOL_VERSION,
        job_id: jobId,
        command,
        payload: payload || {},
      };
      await this.fs.promises.writeFile(requestPath, JSON.stringify(request), {
        encoding: "utf8",
        mode: 0o600,
      });
      this.#throwIfCanceled(control);
      const launch = this.command();
      const args = [...launch.prefix, "--request", requestPath, "--response", responsePath];
      this.#throwIfCanceled(control);
      this.jobs.set(jobId, {jobId, status: "running"});
      child = this.spawn(launch.executable, args, {
        windowsHide: true,
        shell: false,
        stdio: ["ignore", "pipe", "pipe"],
      });
      control.child = child;
      childClosed = false;
      let stdoutBuffer = "";
      child.stdout.on("data", (chunk) => {
        stdoutBuffer += String(chunk);
        const lines = stdoutBuffer.split(/\r?\n/);
        stdoutBuffer = lines.pop();
        for (const line of lines) this.#acceptProgress(line, jobId);
      });
      child.stderr.on("data", (chunk) => {
        stderrTail = `${stderrTail}${String(chunk)}`.slice(-2048);
      });
      const exit = await waitForExit(child, timeoutMs, {
        terminate: () => this.#terminate(control),
        terminationGraceMs: this.terminationGraceMs,
      });
      childClosed = true;
      if (control.canceled && control.terminatePromise) {
        await this.#awaitTermination(control);
      }
      this.#throwIfCanceled(control);
      if (stdoutBuffer.trim()) this.#acceptProgress(stdoutBuffer, jobId);
      const response = JSON.parse(await this.fs.promises.readFile(responsePath, "utf8"));
      if (response.protocol_version !== PROTOCOL_VERSION || response.job_id !== jobId) {
        throw new Error("worker response identity mismatch");
      }
      if (response.ok !== true) {
        const error = new Error(sanitizeText(response.error && response.error.message));
        error.code = response.error && response.error.code || "WORKER_FAILED";
        throw error;
      }
      if (exit.code !== 0) throw new Error("worker exited unsuccessfully");
      const consumed = consumeJob ? await consumeJob(jobDir, response) : undefined;
      this.jobs.set(jobId, {jobId, status: "completed"});
      return {jobId, result: response.result, consumed};
    } catch (error) {
      if (error && error.closePromise) {
        childClosed = error.childClosed === true;
        lateClose = error.closePromise;
      }
      let effectiveError = error;
      if (control.canceled
          && control.terminatePromise
          && (!effectiveError || effectiveError.code !== "PROCESS_TERMINATION_FAILED")) {
        try {
          await this.#awaitTermination(control);
        } catch (terminationError) {
          effectiveError = terminationError;
        }
      }
      const canceled = control.canceled
        && (!effectiveError || effectiveError.code !== "PROCESS_TERMINATION_FAILED");
      const message = canceled
        ? "job canceled"
        : sanitizeText(effectiveError && effectiveError.message, stderrTail);
      this.jobs.set(jobId, {jobId, status: canceled ? "canceled" : "failed", error: message});
      const safe = new Error(message);
      safe.code = canceled
        ? "JOB_CANCELED"
        : effectiveError && effectiveError.code || "WORKER_FAILED";
      throw safe;
    } finally {
      const cleanup = () => this.fs.promises.rm(jobDir, {recursive: true, force: true}).catch(() => {});
      control.settled = true;
      if (child && !childClosed && !control.terminatePromise) {
        void this.#terminate(control).catch(() => {});
      }
      if (child && !childClosed && lateClose) {
        lateClose.then(cleanup, cleanup);
      } else {
        await cleanup();
      }
      if (this.controls.get(jobId) === control) this.controls.delete(jobId);
    }
  }

  #throwIfCanceled(control) {
    if (!control.canceled) return;
    const error = new Error("job canceled");
    error.code = "JOB_CANCELED";
    throw error;
  }

  #terminate(control) {
    if (!control.child) return Promise.resolve();
    if (!control.terminatePromise) {
      control.terminatePromise = Promise.resolve().then(() => this.terminate(control.child));
    }
    return control.terminatePromise;
  }

  #awaitTermination(control) {
    if (!control.terminatePromise) return Promise.resolve();
    return new Promise((resolve, reject) => {
      let settled = false;
      const timer = setTimeout(() => {
        if (settled) return;
        settled = true;
        reject(processTerminationError("worker process termination timed out"));
      }, this.terminationGraceMs);
      control.terminatePromise.then(
        (value) => {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          resolve(value);
        },
        (error) => {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          reject(error);
        },
      );
    });
  }

  #publishProgress(publicValue) {
    this.onProgress(publicValue);
  }

  #acceptProgress(line, jobId) {
    let value;
    try {
      value = JSON.parse(line);
    } catch {
      return;
    }
    if (!value || value.type !== "progress" || value.job_id !== jobId) return;
    const publicValue = {
      jobId,
      phase: typeof value.phase === "string" ? value.phase : "",
      current: Number.isInteger(value.current) ? value.current : 0,
      total: Number.isInteger(value.total) ? value.total : 0,
      message: sanitizeText(value.message, "", ""),
    };
    this.jobs.set(jobId, {...publicValue, status: "running"});
    this.#publishProgress(publicValue);
  }
}

async function terminateProcessTree(child, {
  platform = process.platform,
  env = process.env,
  spawn = defaultSpawn,
} = {}) {
  if (!child || typeof child.once !== "function") {
    throw processTerminationError("invalid worker child");
  }
  let rootClosed = child.exitCode !== null && child.exitCode !== undefined
    || child.signalCode !== null && child.signalCode !== undefined;
  const markRootClosed = () => { rootClosed = true; };
  child.once("close", markRootClosed);
  try {
    if (rootClosed) return;
    if (platform !== "win32") {
      if (typeof child.kill !== "function") throw processTerminationError("worker cannot be killed");
      const signaled = child.kill();
      if (signaled === false && !rootClosed) {
        throw processTerminationError("worker process termination failed");
      }
      return;
    }
    if (!Number.isInteger(child.pid) || child.pid <= 0) {
      throw processTerminationError("invalid worker PID");
    }
    const systemRoot = env && (env.SystemRoot || env.WINDIR);
    if (typeof systemRoot !== "string" || !path.win32.isAbsolute(systemRoot)) {
      throw processTerminationError("Windows system root is unavailable");
    }
    const executable = path.win32.join(systemRoot, "System32", "taskkill.exe");
    const args = ["/PID", String(child.pid), "/T", "/F"];
    const result = await waitForCommand(spawn(executable, args, {
      windowsHide: true,
      shell: false,
      stdio: "ignore",
    }));
    if (result.code === 0) return;
    if (result.code === 128 && rootClosed) return;
    throw processTerminationError(`taskkill failed with exit code ${result.code}`);
  } catch (error) {
    if (error && error.code === "PROCESS_TERMINATION_FAILED") throw error;
    throw processTerminationError(error && error.message || "worker process termination failed");
  } finally {
    if (typeof child.removeListener === "function") child.removeListener("close", markRootClosed);
  }
}

function waitForCommand(command) {
  return new Promise((resolve, reject) => {
    let settled = false;
    command.once("error", (error) => {
      if (settled) return;
      settled = true;
      reject(error);
    });
    command.once("close", (code, signal) => {
      if (settled) return;
      settled = true;
      resolve({code, signal});
    });
  });
}

function processTerminationError(message) {
  const error = new Error(message);
  error.code = "PROCESS_TERMINATION_FAILED";
  return error;
}

function waitForExit(child, timeoutMs, {
  terminate = terminateProcessTree,
  terminationGraceMs = 5000,
} = {}) {
  return new Promise((resolve, reject) => {
    let settled = false;
    let timedOut = false;
    let childClosed = false;
    let terminationSettled = false;
    let graceTimer = null;
    let resolveClose;
    const closePromise = new Promise((closeResolve) => {
      resolveClose = closeResolve;
    });
    const timeoutError = (closed) => {
      const error = new Error("worker timed out");
      error.childClosed = closed;
      error.closePromise = closePromise;
      return error;
    };
    const finish = (callback) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (graceTimer) clearTimeout(graceTimer);
      callback();
    };
    const timer = setTimeout(() => {
      if (settled) return;
      timedOut = true;
      graceTimer = setTimeout(() => {
        finish(() => reject(timeoutError(childClosed)));
      }, terminationGraceMs);
      Promise.resolve()
        .then(() => terminate(child))
        .then(() => {
          terminationSettled = true;
          if (settled) return;
          if (childClosed) {
            finish(() => reject(timeoutError(true)));
          }
        })
        .catch((error) => {
          terminationSettled = true;
          error.childClosed = childClosed;
          error.closePromise = closePromise;
          finish(() => reject(error));
        });
    }, timeoutMs);
    child.once("error", (error) => {
      if (settled) return;
      error.childClosed = childClosed;
      error.closePromise = closePromise;
      finish(() => reject(error));
    });
    child.once("close", (code, signal) => {
      childClosed = true;
      resolveClose({code, signal});
      if (settled) return;
      if (timedOut) {
        if (terminationSettled) finish(() => reject(timeoutError(true)));
      } else {
        finish(() => resolve({code, signal}));
      }
    });
  });
}

function sanitizeText(value, diagnostic = "", fallback = "worker failed") {
  let text = String(value || diagnostic || fallback).replace(/[\r\n]+/g, " ");
  text = text.replace(/[A-Za-z]:[\\/][^"'<>|\r\n]*/g, "[path]");
  text = text.replace(/\\\\[^"'<>|\r\n]*/g, "[path]");
  text = text.replace(/(api[_-]?key|token|secret)\s*[=:]\s*\S+/gi, "$1=[redacted]");
  return text.slice(-512);
}

module.exports = {
  PROTOCOL_VERSION,
  WorkerClient,
  sanitizeText,
  terminateProcessTree,
  waitForExit,
};
