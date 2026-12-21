'use strict';
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('guard', {
  onStatus: (fn) => ipcRenderer.on('status', (_e, st) => fn(st)),
  quit: (id) => ipcRenderer.invoke('quit-app', id),
  refresh: () => ipcRenderer.invoke('refresh'),
  settings: (change) => ipcRenderer.invoke('settings', change),
});
