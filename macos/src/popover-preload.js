'use strict';
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('guardMenu', {
  onReading: (fn) => ipcRenderer.on('monitor', (_e, r) => fn(r)),
  open: (id) => ipcRenderer.send('monitor:open', String(id)),
  close: () => ipcRenderer.send('monitor:close'),
});
