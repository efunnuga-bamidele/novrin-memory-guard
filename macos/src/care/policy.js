'use strict';
// What Memory Guard may remove, and how. Every removal passes through check(); no other module deletes.
const path = require('path');

/** Browsing data that may be deleted, by exact name inside a browser profile. Never bookmarks or passwords;
 * Firefox history lives in the same file as its bookmarks (places.sqlite), so it is not here. */
const CHROMIUM = ['Google/Chrome', 'BraveSoftware/Brave-Browser', 'Microsoft Edge', 'Chromium', 'Vivaldi', 'Arc/User Data'];
const CHROMIUM_FILES = ['History', 'History-journal', 'Cookies', 'Cookies-journal', 'Network/Cookies', 'Network/Cookies-journal'];
const CACHE_DIRS = ['Cache', 'Code Cache', 'GPUCache', 'CachedData', 'DawnGraphiteCache', 'DawnWebGPUCache'];
const FIREFOX_FILES = ['cookies.sqlite', 'cookies.sqlite-wal', 'cookies.sqlite-shm'];
const SAFARI_FILES = ['Library/Safari/History.db', 'Library/Safari/History.db-wal', 'Library/Safari/History.db-shm',
  'Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies'];

/** Folders whose contents (never the folder itself) may be deleted for good. */
const DELETE_ROOTS = ['Library/Caches', 'Library/Logs', '.Trash', 'Library/Developer/Xcode/DerivedData',
  'Library/Developer/Xcode/iOS DeviceSupport', 'Library/Developer/CoreSimulator/Caches', '.npm/_cacache', '.gradle/caches'];
/** App data an uninstall may put in the Trash: exactly one level below these. */
const APP_DATA = ['Application Support', 'Preferences', 'Containers', 'Group Containers', 'Saved Application State', 'HTTPStorages',
  'WebKit', 'LaunchAgents', 'Application Scripts', 'Caches', 'Logs', 'Cookies'].map((d) => `Library/${d}`);
const HOME_FOLDERS = ['Applications', 'Desktop', 'Documents', 'Downloads', 'Library', 'Movies', 'Music', 'Pictures', 'Public', 'Sites'];
const MAIL_COPIES = 'Library/Containers/com.apple.mail/Data/Library/Mail Downloads';
const LIBRARY_PACKAGE = /\.(photoslibrary|musiclibrary|tvlibrary|aplibrary|migratedphotolibrary|imovielibrary|fcpbundle|sparsebundle)$/i;
const OWN = /novrin.?memory.?guard|org\.novrin\.memoryguard/i;
const NEVER_APP_DATA = /^((groups?\.)?com\.apple(\.|$)|ByHost$|\.GlobalPreferences|AddressBook$|MobileSync$|CloudDocs$|Knowledge$|CallHistory|com\.apple|Apple$|Keychains$)/i;
/** Folders that hold browser profiles (bookmarks, saved passwords) or a password manager's vault. */
const VAULT = /^(Google|Firefox|Mozilla|BraveSoftware|Microsoft Edge.*|Chromium|Vivaldi|Arc|Opera.*|com\.operasoftware\..*|Orion|Zen|LibreWolf|Waterfox|Tor ?Browser.*|Thunderbird|Yandex.*|Comet|Dia|Floorp|Sidekick|Whale|Naver|Maxthon|SeaMonkey|Pale ?Moon|Camino|Sigma ?OS.*|Min)$|1password|agilebits|bitwarden|keepass|lastpass|dashlane|enpass|proton.?pass|strongbox|duckduckgo|kagi|nordpass|roboform|siber|keeper|passwarden|padloc|buttercup|secrets/i;

/** Folders that a cloud service keeps in step: removing there removes everywhere. */
const CLOUD = /^(Dropbox|OneDrive|Google ?Drive|iCloud Drive|pCloud ?Drive|MEGA|MEGAsync|Nextcloud|ownCloud|Creative Cloud Files|Synology ?Drive|Proton ?Drive|Tresorit|Seafile)( |-|\(|$)|^Box( |-|\(|$)|^Sync$|^.+ Dropbox$/i;
const NO = 'Memory Guard never removes this.';
const below = (rel, root) => (rel.startsWith(`${root}/`) ? rel.slice(root.length + 1) : null);

function deletable(rel) {
  for (const r of DELETE_ROOTS) {
    const rest = below(rel, r);
    if (rest) return r !== 'Library/Caches' || !/^(CloudKit|FamilyCircle)(\/|$)/.test(rest);
  }
  if (rel.startsWith('Library/Containers/')) {
    if (/^Library\/Containers\/[^/]+\/Data\/Library\/(Caches|Logs)\/.+/.test(rel)) return true;
  }
  if (SAFARI_FILES.includes(rel)) return true;
  const sup = below(rel, 'Library/Application Support');
  if (!sup) return false;
  for (const b of CHROMIUM) {
    const rest = below(sup, b);
    const cut = rest ? rest.indexOf('/') : -1;
    if (cut > 0 && /^(Default|Profile \d+|Guest Profile)$/.test(rest.slice(0, cut))) {
      const name = rest.slice(cut + 1);
      return CHROMIUM_FILES.includes(name) || CACHE_DIRS.includes(name);
    }
  }
  const fox = /^Firefox\/Profiles\/[^/]+\/(.+)$/.exec(sup);
  if (fox) return FIREFOX_FILES.includes(fox[1]);
  const parts = sup.split('/'); // an Electron app's own cache folders: <App>/Cache
  return parts.length === 2 && CACHE_DIRS.includes(parts[1]);
}

function trashable(rel, dir) {
  if (below(rel, MAIL_COPIES)) return true;
  const parts = rel.split('/');
  if (parts[0] === 'Library') {
    return APP_DATA.some((r) => { const rest = below(rel, r); if (!rest || rest.includes('/')) return false;
      const name = rest.replace(/^[A-Z0-9]{10}\./, ''); // a team id in front must not hide whose it is
      return !NEVER_APP_DATA.test(name) && (/^Library\/(Caches|Logs)$/.test(r) || !VAULT.test(name)); });
  }
  if (/^library$/i.test(parts[0])) return false; // the same folder on a disk that ignores case
  if (parts.some((p) => p.startsWith('.'))) return false;
  if (parts.some((p) => LIBRARY_PACKAGE.test(p))) return false;
  if (parts.some((p, i) => CLOUD.test(p) && (dir !== false || i < parts.length - 1))) return false;
  if (parts[0] === 'Applications') return parts.length <= 3 && /\.app$/i.test(rel) && !parts.slice(0, -1).some((p) => /\.app$/i.test(p));
  return !(parts.length === 1 && HOME_FOLDERS.some((f) => f.toLowerCase() === parts[0].toLowerCase()));
}

/** `dir`: false when `p` is known to be a file, so that a file called "Dropbox (1).pdf" is not taken for a cloud folder.
 * null when `p` may be removed with `mode` ('trash' | 'delete'); else the reason it may not. `home` is canonical. */
function check(p, mode, home, dir) {
  if (typeof p !== 'string' || !path.isAbsolute(p) || path.normalize(p) !== p || p.endsWith('/') || p.includes('\0')) return NO;
  if (OWN.test(p)) return 'This belongs to Memory Guard itself.';
  if (mode === 'trash') {
    const m = /^\/Applications\/(?:[^/]+\/)?[^/]+\.app$/i.exec(p);
    if (m) return (p.match(/\.app(\/|$)/gi) || []).length === 1 ? null : NO;
  }
  const rel = below(p, home);
  if (!rel) return NO;
  if (mode === 'delete') return deletable(rel) ? null : NO;
  if (mode === 'trash') return trashable(rel, dir) ? null : NO;
  return NO;
}

module.exports = { check, CHROMIUM, CHROMIUM_FILES, CACHE_DIRS, FIREFOX_FILES, SAFARI_FILES, MAIL_COPIES, LIBRARY_PACKAGE, CLOUD, VAULT };
