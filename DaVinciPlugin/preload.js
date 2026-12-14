// The page talks to main.js only through these calls.
const { contextBridge, ipcRenderer } = require('electron/renderer');

contextBridge.exposeInMainWorld('ytd', {
    init: () => ipcRenderer.invoke('ytd:init'),
    context: () => ipcRenderer.invoke('ytd:context'),
    download: (req) => ipcRenderer.invoke('ytd:download', req),
    cancel: (id) => ipcRenderer.invoke('ytd:cancel', id),
    chooseFolder: () => ipcRenderer.invoke('ytd:chooseFolder'),
    saveSettings: (s) => ipcRenderer.invoke('ytd:saveSettings', s),
    reveal: (path) => ipcRenderer.invoke('ytd:reveal', path),
    recent: () => ipcRenderer.invoke('ytd:recent'),
    thumb: (file) => ipcRenderer.invoke('ytd:thumb', file),
    suggest: () => ipcRenderer.invoke('ytd:suggest'),
    useFolder: (folder) => ipcRenderer.invoke('ytd:useFolder', folder),
    again: (key, choices) => ipcRenderer.invoke('ytd:again', key, choices),
    drag: (file) => ipcRenderer.send('ytd:drag', file),
    onRecentChanged: (fn) => ipcRenderer.on('ytd:recentChanged', () => fn()),
    onJob: (fn) => ipcRenderer.on('ytd:job', (_e, j) => fn(j)),
    onClipboard: (fn) => ipcRenderer.on('ytd:clipboard', (_e, t) => fn(t)),
});
