"use strict";

const {contextBridge, ipcRenderer} = require("electron");

const CHANNELS = Object.freeze({
  bootstrap: "app:bootstrap",
  chooseProductRoot: "app:choose-product-root",
  chooseSheet: "dialog:choose-sheet",
  chooseVideo: "dialog:choose-video",
  openProject: "project:open",
  saveProject: "project:save",
  saveProjectAs: "project:save-as",
  replaceProject: "project:replace",
  readAsset: "project:read-asset",
  setDirty: "project:set-dirty",
  writeRecovery: "project:write-recovery",
  discardRecovery: "project:discard-recovery",
  importSheet: "import:sheet",
  listHeroes: "import:list-heroes",
  importHero: "import:hero",
  importVideo: "import:video",
  resizeFrames: "edit:resize-frames",
  flattenFrames: "edit:flatten-frames",
  exportMain: "export:main",
  exportVfx: "export:vfx",
  getJob: "job:get",
  jobCancel: "job:cancel",
  jobProgress: "job:progress",
  requestClose: "app:request-close",
});

contextBridge.exposeInMainWorld("frameTuner", Object.freeze({
  bootstrap: () => ipcRenderer.invoke(CHANNELS.bootstrap),
  chooseProductRoot: () => ipcRenderer.invoke(CHANNELS.chooseProductRoot),
  chooseSheet: () => ipcRenderer.invoke(CHANNELS.chooseSheet),
  chooseVideo: () => ipcRenderer.invoke(CHANNELS.chooseVideo),
  openProject: () => ipcRenderer.invoke(CHANNELS.openProject),
  saveProject: (document) => ipcRenderer.invoke(CHANNELS.saveProject, document),
  saveProjectAs: (document) => ipcRenderer.invoke(CHANNELS.saveProjectAs, document),
  replaceProject: (request) => ipcRenderer.invoke(CHANNELS.replaceProject, request),
  readAsset: (assetId) => ipcRenderer.invoke(CHANNELS.readAsset, assetId),
  setDirty: (document) => ipcRenderer.invoke(CHANNELS.setDirty, document),
  writeRecovery: (document) => ipcRenderer.invoke(CHANNELS.writeRecovery, document),
  discardRecovery: () => ipcRenderer.invoke(CHANNELS.discardRecovery),
  importSheet: (request) => ipcRenderer.invoke(CHANNELS.importSheet, request),
  listHeroes: () => ipcRenderer.invoke(CHANNELS.listHeroes),
  importHero: (request) => ipcRenderer.invoke(CHANNELS.importHero, request),
  importVideo: (request) => ipcRenderer.invoke(CHANNELS.importVideo, request),
  resizeFrames: (request) => ipcRenderer.invoke(CHANNELS.resizeFrames, request),
  flattenFrames: (request) => ipcRenderer.invoke(CHANNELS.flattenFrames, request),
  exportMain: (document) => ipcRenderer.invoke(CHANNELS.exportMain, document),
  exportVfx: (document, state, rowIds) => (
    ipcRenderer.invoke(CHANNELS.exportVfx, {document, state, rowIds})
  ),
  getJob: (jobId) => ipcRenderer.invoke(CHANNELS.getJob, jobId),
  cancelJob: (jobId) => ipcRenderer.invoke(CHANNELS.jobCancel, jobId),
  requestClose: () => ipcRenderer.invoke(CHANNELS.requestClose),
  onProgress: (listener) => {
    if (typeof listener !== "function") throw new TypeError("listener must be a function");
    const wrapped = (_event, value) => listener(value);
    ipcRenderer.on(CHANNELS.jobProgress, wrapped);
    return () => ipcRenderer.removeListener(CHANNELS.jobProgress, wrapped);
  },
}));
