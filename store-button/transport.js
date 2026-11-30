// How the store page reaches the Lavaduct app: each call is a runtime message
// to the background script, which forwards it to the app's native host and
// resolves with the host's reply. content.js loads after this file and only
// talks to the app through this object.
var lavaductTransport = {
  browser: 'Firefox',
  install(id, name) {
    return browser.runtime.sendMessage({ type: 'lavaduct-install', id, name });
  },
  // restart: true only after the app said Firefox lets the add-on go only on
  // a restart, and the user agreed to it.
  remove(id, restart) {
    return browser.runtime.sendMessage({ type: 'lavaduct-remove', id, restart: restart === true });
  },
  // since: when the user clicked (ms epoch). The app only reports work that
  // started after it, so an earlier run's result never answers this click.
  progress(id, since) {
    return browser.runtime.sendMessage({ type: 'lavaduct-progress', id, since });
  },
  installed(id) {
    return browser.runtime.sendMessage({ type: 'lavaduct-installed', id });
  },
};
