import {
  app,
  BrowserWindow,
  ipcMain,
  Menu,
  powerSaveBlocker,
  screen,
  session,
  shell
} from 'electron';
import path from 'node:path';
import { RustBridge } from './bridge';

const isSteamDeck =
  process.env.SteamDeck === '1' ||
  Boolean(process.env.GAMESCOPE_WAYLAND_DISPLAY) ||
  process.argv.includes('--steam-deck');

const isFullScreenRequested = isSteamDeck || process.argv.includes('--fullscreen');

// Hardware accelerated video decode & HDR/Vulkan flags MUST be set before app.whenReady()
if (process.platform === 'linux') {
  app.commandLine.appendSwitch(
    'enable-features',
    'VaapiVideoDecodeLinuxGL,VaapiVideoDecoder,Vulkan,UseOzonePlatform'
  );
  app.commandLine.appendSwitch('ozone-platform-hint', 'auto');
} else if (process.platform === 'win32') {
  app.commandLine.appendSwitch(
    'enable-features',
    'D3D11VideoDecoder,MediaFoundationD3D11VideoCapture,PlatformHEVCDecoderSupport'
  );
}
app.commandLine.appendSwitch('ignore-gpu-blocklist');
app.commandLine.appendSwitch('enable-accelerated-video-decode');
app.commandLine.appendSwitch('enable-gpu-rasterization');
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');

const bridge = new RustBridge();
let mainWindow: BrowserWindow | null = null;
let wakeBlockerId: number | null = null;

function isAllowedStreamingCertHost(requestUrl: string): boolean {
  try {
    const parsed = new URL(requestUrl);
    const host = parsed.hostname.toLowerCase();
    return (
      host.endsWith('.nvidiagrid.net') ||
      host.endsWith('.geforcenow.com') ||
      parsed.pathname.startsWith('/nvst') ||
      /^192\.168\./.test(host) ||
      /^10\./.test(host) ||
      /^172\.(1[6-9]|2\d|3[01])\./.test(host)
    );
  } catch {
    return false;
  }
}

app.on('certificate-error', (event, _webContents, url, _error, _certificate, callback) => {
  if (isAllowedStreamingCertHost(url)) {
    event.preventDefault();
    callback(true);
  } else {
    callback(false);
  }
});

function createMainWindow(): void {
  const primary = screen.getPrimaryDisplay();
  const bounds = primary.bounds;

  mainWindow = new BrowserWindow({
    width: isSteamDeck ? bounds.width : 1360,
    height: isSteamDeck ? bounds.height : 860,
    minWidth: 1024,
    minHeight: 680,
    fullscreen: isFullScreenRequested,
    frame: !isSteamDeck,
    backgroundColor: '#090c12',
    title: 'PrismPlay',
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      webviewTag: true,
      sandbox: false
    }
  });

  if (process.env.VITE_DEV_SERVER_URL) {
    void mainWindow.loadURL(process.env.VITE_DEV_SERVER_URL);
  } else {
    void mainWindow.loadFile(path.join(__dirname, '../renderer/index.html'));
  }

  mainWindow.webContents.setWindowOpenHandler(({ url }) => {
    void shell.openExternal(url);
    return { action: 'deny' };
  });

  mainWindow.on('closed', () => {
    mainWindow = null;
  });
}

function configureMenu(): void {
  const template: Electron.MenuItemConstructorOptions[] = [
    {
      label: 'File',
      submenu: [
        {
          label: 'Toggle Fullscreen',
          accelerator: 'F11',
          click: () => {
            if (!mainWindow) return;
            mainWindow.setFullScreen(!mainWindow.isFullScreen());
          }
        },
        { type: 'separator' },
        { role: 'quit' }
      ]
    },
    {
      label: 'Edit',
      submenu: [{ role: 'copy' }, { role: 'paste' }, { role: 'selectAll' }]
    },
    {
      label: 'View',
      submenu: [{ role: 'reload' }, { role: 'toggleDevTools' }]
    }
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

function registerIpcHandlers(): void {
  ipcMain.handle('prism:rpc', async (_event, method: string, params?: Record<string, unknown>) => {
    return bridge.call(method, params ?? {});
  });

  ipcMain.handle('prism:platformInfo', () => {
    const primary = screen.getPrimaryDisplay();
    return {
      os: process.platform,
      arch: process.arch,
      isSteamDeck,
      displayWidth: Math.round(primary.size.width * primary.scaleFactor),
      displayHeight: Math.round(primary.size.height * primary.scaleFactor),
      scaleFactor: primary.scaleFactor
    };
  });

  ipcMain.handle('prism:openExternal', async (_event, url: string) => {
    await shell.openExternal(url);
    return true;
  });

  ipcMain.handle('prism:setFullscreen', (_event, enabled: boolean) => {
    mainWindow?.setFullScreen(enabled);
    return mainWindow?.isFullScreen() ?? false;
  });

  ipcMain.handle('prism:setWakeLock', (_event, active: boolean) => {
    if (active && wakeBlockerId === null) {
      wakeBlockerId = powerSaveBlocker.start('prevent-display-sleep');
    } else if (!active && wakeBlockerId !== null) {
      powerSaveBlocker.stop(wakeBlockerId);
      wakeBlockerId = null;
    }
    return wakeBlockerId !== null;
  });

  ipcMain.handle('prism:clearPartition', async (_event, partition: string) => {
    const ses = session.fromPartition(partition);
    await ses.clearStorageData();
    return true;
  });
}

app.whenReady().then(() => {
  configureMenu();
  registerIpcHandlers();
  createMainWindow();

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) {
      createMainWindow();
    }
  });
});

app.on('window-all-closed', () => {
  if (wakeBlockerId !== null) {
    powerSaveBlocker.stop(wakeBlockerId);
    wakeBlockerId = null;
  }
  bridge.dispose();
  if (process.platform !== 'darwin') {
    app.quit();
  }
});
