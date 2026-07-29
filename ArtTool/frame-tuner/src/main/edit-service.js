"use strict";

const path = require("node:path");

class EditService {
  constructor({session, workerClient, importService} = {}) {
    if (!session || !workerClient || !importService) {
      throw new TypeError("session, workerClient, and importService are required");
    }
    this.session = session;
    this.workerClient = workerClient;
    this.importService = importService;
  }

  async resizeFrames(request) {
    this.#requireDocument();
    this.#workerCanvas();
    const files = new Map();
    request.assetIds.forEach((assetId, index) => {
      files.set(assetId, path.join("input", `${index}.png`));
    });
    return this.workerClient.run(
      "resize_frames",
      (jobDir) => ({
        temp_dir: jobDir,
        frames: request.assetIds.map((assetId) => path.join(jobDir, files.get(assetId))),
        out_dir: path.join(jobDir, "output"),
        canvas: `${this.session.document.canvas[0]}x${this.session.document.canvas[1]}`,
        ...(request.contentScale === undefined ? {} : {content_scale: request.contentScale}),
        ...(request.contentHeight === undefined ? {} : {content_height: request.contentHeight}),
        ...(request.minMargin === undefined ? {} : {min_margin: request.minMargin}),
        ...(request.resample === undefined ? {} : {resample: request.resample}),
      }),
      {
        prepareJob: (jobDir, client) => this.#stageAssets(jobDir, files, client),
        consumeJob: (jobDir) => this.importService.registerNormalizedFrames(
          path.join(jobDir, "output"),
          {kind: request.kind, state: request.state},
        ),
      },
    ).then((result) => result.consumed);
  }

  async flattenFrames(request) {
    this.#requireDocument();
    this.#workerCanvas();
    const assetIds = [];
    const remember = (assetId) => {
      if (!assetIds.includes(assetId)) assetIds.push(assetId);
    };
    for (const frame of request.frames) {
      remember(frame.baseAssetId);
      frame.effects.forEach((effect) => remember(effect.assetId));
    }
    const files = new Map(assetIds.map((assetId, index) => (
      [assetId, path.join("input", `${index}.png`)]
    )));
    return this.workerClient.run(
      "flatten_frames",
      (jobDir) => ({
        temp_dir: jobDir,
        plan: path.join(jobDir, "plan.json"),
        out_dir: path.join(jobDir, "output"),
        name_prefix: this.session.document.base_key.split("/").at(-1),
        state: request.state,
      }),
      {
        prepareJob: async (jobDir, client) => {
          await this.#stageAssets(jobDir, files, client);
          const plan = {
            version: 2,
            frames: request.frames.map((frame, index) => ({
              img: index,
              base: path.join(jobDir, files.get(frame.baseAssetId)),
              effects: frame.effects.map((effect) => ({
                file: path.join(jobDir, files.get(effect.assetId)),
                sx: effect.transform.scale_x,
                sy: effect.transform.scale_y,
                dx: effect.transform.x,
                dy: effect.transform.y,
                alpha: effect.transform.opacity,
                order: effect.order,
              })),
            })),
          };
          await client.writePreparedFile(
            jobDir,
            "plan.json",
            Buffer.from(JSON.stringify(plan), "utf8"),
          );
        },
        consumeJob: (jobDir) => this.importService.registerNormalizedFrames(
          path.join(jobDir, "output"),
          {kind: request.kind, state: request.state},
        ),
      },
    ).then((result) => result.consumed);
  }

  async #stageAssets(jobDir, files, client) {
    for (const [assetId, relative] of files) {
      const value = this.session.assets.get(assetId);
      const buffer = Buffer.isBuffer(value) ? value : value && value.buffer;
      if (!Buffer.isBuffer(buffer) || !this.session.document.assets[assetId]) {
        throw new Error(`asset ${assetId} is unavailable`);
      }
      await client.writePreparedFile(jobDir, relative, buffer);
    }
  }

  #requireDocument() {
    if (!this.session.document) throw new Error("project session has no document");
  }

  #workerCanvas() {
    const [width, height] = this.session.document.canvas;
    if (width < 16 || height < 16 || width > 2048 || height > 2048) {
      throw new Error("project canvas is outside the worker range 16..2048");
    }
    return [width, height];
  }
}

module.exports = {EditService};
