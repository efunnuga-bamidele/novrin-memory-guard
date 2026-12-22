'use strict';
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('guard', {
  onStatus: (fn) => ipcRenderer.on('status', (_e, st) => fn(st)),
  quit: (id) => ipcRenderer.invoke('quit-app', id),
  refresh: () => ipcRenderer.invoke('refresh'),
  settings: (change) => ipcRenderer.invoke('settings', change),
});
contextBridge.exposeInMainWorld('care', {
  scan: (section, opts) => ipcRenderer.invoke('care:scan', section, opts),
  cancel: (section) => ipcRenderer.invoke('care:cancel', section),
  remove: (ids) => ipcRenderer.invoke('care:remove', ids),
  act: (section, name, arg) => ipcRenderer.invoke('care:act', section, name, arg),
  reveal: (id) => ipcRenderer.invoke('care:reveal', id),
  openPrivacy: (pane) => ipcRenderer.invoke('care:privacy', pane),
  onProgress: (fn) => ipcRenderer.on('care:progress', (_e, p) => fn(p)),
  onOpen: (fn) => ipcRenderer.on('care:open', (_e, id) => fn(id)),
});
