const { EventEmitter } = require('node:events');

const windows = [];

class View {
  constructor() { this.children = []; }
  addChildView(view) { this.children.push(view); }
}

class WebContents extends EventEmitter {
  constructor() { super(); this.css = []; this.scripts = []; }
  setUserAgent(agent) { this.userAgent = agent; }
  insertCSS(css) { this.css.push(css); }
  executeJavaScript(code) { this.scripts.push(code); }
  openDevTools() {}
}

class WebContentsView extends View {
  constructor(options) { super(); this.options = options; this.webContents = new WebContents(); this.background = null; }
  setBackgroundColor(color) { this.background = color; }
}

class BaseWindow extends EventEmitter {
  static getAllWindows() { return windows.slice(); }
}

class BrowserWindow extends BaseWindow {
  constructor(options = {}) {
    super();
    this.options = options;
    this.background = options.backgroundColor ?? '#FFFFFF';
    this.webContents = new WebContents();
    this.contentView = new View();
    windows.push(this);
  }
  setBackgroundColor(color) { this.background = color; }
  getBackgroundColor() { return this.background; }
  setMenuBarVisibility() {}
  isDestroyed() { return false; }
  getContentBounds() { return { x: 0, y: 0, width: 1, height: 1 }; }
  getSize() { return [1, 1]; }
  setSize() {}
}

class NativeTray extends EventEmitter {
  constructor(image) { super(); this.image = image; this.contextMenu = null; this.popups = 0; this.destroyed = false; }
  setImage(image) { this.image = image; }
  setContextMenu(menu) { this.contextMenu = menu; }
  popUpContextMenu() { this.popups += 1; }
  isDestroyed() { return this.destroyed; }
  destroy() { this.destroyed = true; }
}

function Tray(image) { return new NativeTray(image); }
Tray.prototype = NativeTray.prototype;

const nativeTheme = Object.assign(new EventEmitter(), { shouldUseDarkColors: true });

module.exports = {
  View, WebContentsView, BaseWindow, BrowserWindow, Tray, nativeTheme,
  BrowserView: undefined,
  Menu: { setApplicationMenu() {} },
  shell: { openExternal() { throw new Error('the real openExternal must not be used'); }, openPath() { return 'kept'; } },
};
