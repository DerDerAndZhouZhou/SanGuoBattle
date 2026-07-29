"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const ProjectModel = require("../shared/project-model");

class ExportService {
  constructor({
    productRoot,
    session,
    workerClient = null,
    compile = null,
    verify = null,
    regenerateManifest = null,
    sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds)),
    fsImpl = fs,
  } = {}) {
    if (!session) throw new TypeError("session is required");
    this.productRoot = productRoot;
    this.session = session;
    this.workerClient = workerClient;
    this.compile = compile || ((request) => this.#compileWithWorker(request));
    this.verify = verify || ((filePath, expectedBaseKey) => (
      this.#verifyWithWorker(filePath, expectedBaseKey)
    ));
    this.regenerateManifest = regenerateManifest || (() => this.#manifestWithWorker());
    this.sleep = sleep;
    this.fs = fsImpl;
  }

  async exportMain(document, assets = this.session.assets) {
    const exportDocument = structuredClone(document);
    this.#validateDocument(exportDocument);
    const exportAssets = snapshotExportAssets(assets, exportDocument);
    const compiled = await this.compile({
      kind: "main",
      document: exportDocument,
      assets: exportAssets,
    });
    validatePackageSet(compiled.packages, ["main"]);
    const installed = await this.#installPackages(
      compiled.packages,
      (item) => path.join(
        this.productRoot,
        "Game",
        "resources",
        "art",
        ...exportDocument.base_key.split("/"),
      ) + ".hdanim",
      () => exportDocument.base_key,
    );
    return this.#finish("main", [], installed);
  }

  async exportVfx(document, stateName, checkedRowIds, assets = this.session.assets) {
    const exportDocument = structuredClone(document);
    const exportedRowIds = Array.isArray(checkedRowIds) ? [...checkedRowIds] : checkedRowIds;
    this.#validateDocument(exportDocument);
    const exportAssets = snapshotExportAssets(assets, exportDocument);
    const state = exportDocument.states[stateName];
    if (!state || !Array.isArray(exportedRowIds) || exportedRowIds.length === 0) {
      throw new Error("current state and checked row ids are required");
    }
    const rowMap = new Map(state.effect_rows.map((row) => [row.id, row]));
    const vfxIds = [];
    const seen = new Set();
    for (const rowId of exportedRowIds) {
      const row = rowMap.get(rowId);
      if (!row || row.output !== "vfx" || !row.vfx_id) {
        throw new Error(`checked row ${String(rowId)} must exist and output vfx`);
      }
      if (!seen.has(row.vfx_id)) {
        seen.add(row.vfx_id);
        vfxIds.push(row.vfx_id);
      }
    }
    const compiled = await this.compile({
      kind: "vfx",
      document: exportDocument,
      assets: exportAssets,
      selectedVfxIds: vfxIds,
    });
    validatePackageSet(compiled.packages, vfxIds);
    const installed = await this.#installPackages(
      compiled.packages,
      (item) => path.join(
        this.productRoot,
        "Game",
        "resources",
        "art",
        "vfx",
        `${item.id}.hdanim`,
      ),
      (item) => `vfx/${item.id}`,
    );
    return this.#finish("vfx", vfxIds, installed);
  }

  async #finish(kind, vfxIds, packages) {
    const successes = packages.filter((item) => item.ok);
    const manifest = successes.length > 0
      ? await this.#regenerateManifest()
      : {ok: false, skipped: true, degraded: false};
    return {kind, vfxIds, packages, manifest};
  }

  async #installPackages(packages, targetFor, expectedBaseKeyFor) {
    const results = [];
    for (const item of packages || []) {
      if (!item || item.ok !== true || !Buffer.isBuffer(item.bytes)) {
        results.push({
          id: item && item.id || "unknown",
          ok: false,
          error: item && item.error || "compile failed",
        });
        continue;
      }
      const target = targetFor(item);
      const temporary = path.join(
        path.dirname(target),
        `.${path.basename(target)}.${crypto.randomUUID()}.tmp`,
      );
      try {
        await this.fs.promises.mkdir(path.dirname(target), {recursive: true});
        const expectedBaseKey = expectedBaseKeyFor(item);
        const handle = await this.fs.promises.open(temporary, "wx", 0o600);
        try {
          await handle.writeFile(item.bytes);
          await handle.sync();
        } finally {
          await handle.close();
        }
        const report = await this.verify(temporary, expectedBaseKey);
        if (!report || report.all_ok !== true || report.base_key !== expectedBaseKey) {
          throw new Error("bundle verify failed");
        }
        if (item.verifyReport && (
          item.verifyReport.all_ok !== true || item.verifyReport.base_key !== expectedBaseKey
        )) {
          throw new Error("job bundle verify report mismatch");
        }
        await this.fs.promises.rename(temporary, target);
        results.push({id: item.id, ok: true, report});
      } catch (error) {
        await this.fs.promises.rm(temporary, {force: true}).catch(() => {});
        results.push({id: item.id, ok: false, error: safeMessage(error)});
      }
    }
    return results;
  }

  async #regenerateManifest() {
    let lastError;
    for (let attempt = 0; attempt < 2; attempt += 1) {
      try {
        const report = await this.regenerateManifest();
        return {ok: true, degraded: false, report};
      } catch (error) {
        lastError = error;
        if (attempt === 0) await this.sleep(2000);
      }
    }
    return {ok: false, degraded: true, error: safeMessage(lastError)};
  }

  #validateDocument(document) {
    const validation = ProjectModel.validateProject(document);
    if (!validation.ok) throw new Error(`invalid project: ${validation.errors.join("; ")}`);
    if (!this.productRoot) throw new Error("Product root is unavailable");
  }

  async #prepareProject(jobDir, document, assets, client) {
    const projectRoot = path.join(jobDir, "project");
    await client.writePreparedFile(
      jobDir,
      path.join("project", "project.json"),
      Buffer.from(JSON.stringify(document), "utf8"),
    );
    const referenced = new Set(Object.keys(document.assets));
    const writtenEntries = new Set();
    for (const assetId of referenced) {
      const metadata = document.assets[assetId];
      const value = assets.get(assetId);
      const buffer = Buffer.isBuffer(value) ? value : value && value.buffer;
      if (!Buffer.isBuffer(buffer)) throw new Error(`asset ${assetId} has no buffer`);
      const digest = crypto.createHash("sha256").update(buffer).digest("hex");
      if (digest !== metadata.sha256) throw new Error(`asset ${assetId} hash mismatch`);
      if (!writtenEntries.has(metadata.entry)) {
        await client.writePreparedFile(jobDir, path.join("project", metadata.entry), buffer);
        writtenEntries.add(metadata.entry);
      }
    }
    return projectRoot;
  }

  async #compileWithWorker({kind, document, assets, selectedVfxIds = []}) {
    if (!this.workerClient) throw new Error("worker client is unavailable");
    const command = kind === "main" ? "export_main_bundle" : "export_vfx_bundles";
    const response = await this.workerClient.run(
      command,
      (jobDir) => kind === "main"
        ? {
          temp_dir: jobDir,
          project_path: path.join(jobDir, "project", "project.json"),
          assets_root: path.join(jobDir, "project"),
          output_path: path.join(jobDir, "output", ...document.base_key.split("/")) + ".hdanim",
        }
        : {
          temp_dir: jobDir,
          project_path: path.join(jobDir, "project", "project.json"),
          assets_root: path.join(jobDir, "project"),
          selected_vfx_ids: selectedVfxIds,
          output_root: path.join(jobDir, "output", "vfx"),
        },
      {
        prepareJob: (jobDir, client) => this.#prepareProject(
          jobDir,
          document,
          assets,
          client,
        ),
        consumeJob: async (jobDir, workerResponse) => {
          if (kind === "main") {
            const file = path.join(jobDir, "output", ...document.base_key.split("/")) + ".hdanim";
            const verifyReport = await this.#verifyWithWorker(file, document.base_key);
            return [{
              id: "main",
              ok: workerResponse.result && workerResponse.result.all_ok === true,
              bytes: await this.fs.promises.readFile(file),
              verifyReport,
            }];
          }
          const reports = workerResponse.result && workerResponse.result.bundles;
          validateVfxReports(reports, selectedVfxIds);
          return Promise.all(reports.map(async (report) => {
            if (report.all_ok !== true) {
              return {id: report.vfx_id, ok: false, error: report.error, bytes: null};
            }
            try {
              const file = path.join(jobDir, "output", "vfx", `${report.vfx_id}.hdanim`);
              return {
                id: report.vfx_id,
                ok: true,
                bytes: await this.fs.promises.readFile(file),
                verifyReport: await this.#verifyWithWorker(file, `vfx/${report.vfx_id}`),
              };
            } catch (error) {
              return {id: report.vfx_id, ok: false, error: safeMessage(error), bytes: null};
            }
          }));
        },
      },
    );
    return {packages: response.consumed};
  }

  async #verifyWithWorker(filePath, expectedBaseKey) {
    const response = await this.workerClient.run("verify_bundle", {
      bundle: filePath,
      expected_base_key: expectedBaseKey,
    });
    return response.result;
  }

  async #manifestWithWorker() {
    const gameRoot = path.join(this.productRoot, "Game");
    const response = await this.workerClient.run(
      "regenerate_manifest",
      (jobDir) => ({temp_dir: jobDir, game_root: gameRoot}),
    );
    return {
      files: response.result.files,
      version: response.result.version,
    };
  }
}

function snapshotExportAssets(assets, document) {
  if (!(assets instanceof Map)) throw new TypeError("export assets must be a Map");
  const snapshot = new Map();
  for (const assetId of Object.keys(document.assets)) {
    const value = assets.get(assetId);
    const buffer = Buffer.isBuffer(value) ? value : value && value.buffer;
    if (!Buffer.isBuffer(buffer)) throw new Error(`asset ${assetId} has no buffer`);
    const bytes = Buffer.from(buffer);
    snapshot.set(assetId, Buffer.isBuffer(value) ? bytes : {...value, buffer: bytes});
  }
  return snapshot;
}

function validatePackageSet(packages, expectedIds) {
  if (!Array.isArray(packages)) throw new Error("compile response packages must be an array");
  const ids = packages.map((item) => item && item.id);
  if (ids.some((id) => typeof id !== "string" || !/^[A-Za-z0-9_]+$/.test(id))
      || new Set(ids).size !== ids.length
      || ids.length !== expectedIds.length
      || expectedIds.some((id) => !ids.includes(id))) {
    throw new Error("compile response package ids do not exactly match the request");
  }
}

function validateVfxReports(reports, expectedIds) {
  if (!Array.isArray(reports)) throw new Error("worker VFX response must contain bundles");
  const ids = reports.map((item) => item && item.vfx_id);
  if (ids.some((id) => typeof id !== "string" || !/^[a-z0-9_]+$/.test(id))
      || new Set(ids).size !== ids.length
      || ids.length !== expectedIds.length
      || expectedIds.some((id) => !ids.includes(id))) {
    throw new Error("worker VFX response ids do not exactly match the request");
  }
}

function safeMessage(error) {
  return String(error && error.message || error || "failed").replace(/[\r\n]+/g, " ").slice(-512);
}

module.exports = {ExportService, safeMessage, validatePackageSet, validateVfxReports};
