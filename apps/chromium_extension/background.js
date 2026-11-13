// Minimal MV3 service worker (event-only; no persistent state, no DOM, no Flutter).
// Its sole job is to make the toolbar icon open the agentic chat in the side panel
// instead of a popup. The manifest action has no `default_popup`, so a click reaches
// `chrome.action.onClicked`.
'use strict';

// Preferred path: the browser opens the side panel itself on the action click, inside
// the user gesture. Supported on Chrome/Edge 116+ (our minimum_chrome_version).
if (chrome.sidePanel && chrome.sidePanel.setPanelBehavior) {
  chrome.sidePanel
    .setPanelBehavior({ openPanelOnActionClick: true })
    .catch((e) => console.debug('setPanelBehavior failed', e));
}

// Fallback: if the behavior flag is unavailable or ignored, open the panel ourselves.
// `onClicked` only fires when the action has no default_popup, and this handler still
// runs inside the click gesture, which chrome.sidePanel.open() requires.
chrome.action.onClicked.addListener(async (tab) => {
  try {
    if (!chrome.sidePanel || !chrome.sidePanel.open) return;
    if (tab && Number.isInteger(tab.windowId)) {
      await chrome.sidePanel.open({ windowId: tab.windowId });
    } else {
      const win = await chrome.windows.getCurrent();
      await chrome.sidePanel.open({ windowId: win.id });
    }
  } catch (e) {
    console.debug('sidePanel.open failed', e);
  }
});
