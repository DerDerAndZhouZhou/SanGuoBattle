"use strict";

class ProjectSession {
  constructor() {
    this.clear();
  }

  replace({
    filePath = null,
    document = null,
    assets = new Map(),
    dirty = false,
    recoveryTime = null,
  } = {}) {
    if (!(assets instanceof Map)) throw new TypeError("ProjectSession.assets must be a Map");
    this.filePath = filePath;
    this.document = document;
    this.assets = assets;
    this.dirty = dirty === true;
    this.recoveryTime = recoveryTime;
    return this;
  }

  markDirty(dirty = true) {
    this.dirty = dirty === true;
  }

  markRecoveryWritten(at = new Date()) {
    if (!(at instanceof Date) || Number.isNaN(at.getTime())) {
      throw new TypeError("ProjectSession recovery time must be a valid Date");
    }
    this.recoveryTime = at;
  }

  markSaved(filePath = this.filePath) {
    this.filePath = filePath;
    this.dirty = false;
    this.recoveryTime = null;
  }

  clear() {
    this.filePath = null;
    this.document = null;
    this.assets = new Map();
    this.dirty = false;
    this.recoveryTime = null;
  }
}

module.exports = {ProjectSession};
