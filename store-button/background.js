// Relays the store page's requests to the Lavaduct app through native
// messaging. Firefox starts the app's host for each message; it answers once
// and exits, so every request is its own sendNativeMessage call.
const HOST = 'com.wodiom.lavaduct';

function hostRequest(message) {
  switch (message && message.type) {
    case 'lavaduct-install': return { type: 'install', id: message.id, name: message.name };
    case 'lavaduct-remove': return { type: 'remove', id: message.id, restart: message.restart === true };
    case 'lavaduct-progress': return { type: 'progress', id: message.id, since: message.since };
    case 'lavaduct-installed': return { type: 'installed', id: message.id };
    default: return null;
  }
}

browser.runtime.onMessage.addListener((message, sender, sendResponse) => {
  const request = hostRequest(message);
  if (!request) return;
  browser.runtime.sendNativeMessage(HOST, request).then(sendResponse,
    (e) => sendResponse({ state: 'unreachable', installed: false, error: String((e && e.message) || e) }));
  return true;
});
