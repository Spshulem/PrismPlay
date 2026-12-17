import { contextBridge, ipcRenderer } from 'electron';

export interface PlatformInfo {
  os: string;
  arch: string;
  isSteamDeck: boolean;
  displayWidth: number;
  displayHeight: number;
  scaleFactor: number;
}

contextBridge.exposeInMainWorld('prism', {
  rpc: <T = unknown>(method: string, params?: Record<string, unknown> | unknown[]): Promise<T> =>
    ipcRenderer.invoke('prism:rpc', method, params),
  platformInfo: (): Promise<PlatformInfo> => ipcRenderer.invoke('prism:platformInfo'),
  openExternal: (url: string): Promise<boolean> => ipcRenderer.invoke('prism:openExternal', url),
  setFullscreen: (enabled: boolean): Promise<boolean> =>
    ipcRenderer.invoke('prism:setFullscreen', enabled),
  setWakeLock: (active: boolean): Promise<boolean> => ipcRenderer.invoke('prism:setWakeLock', active),
  clearPartition: (partition: string): Promise<boolean> =>
    ipcRenderer.invoke('prism:clearPartition', partition)
});
