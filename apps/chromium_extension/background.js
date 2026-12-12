// MV3 service worker module.
//
// 1. Makes the toolbar icon open the agentic chat in the side panel. The manifest action has no
//    `default_popup`, so a click reaches `chrome.action.onClicked`.
// 2. Runs the engine bridge (bridge.js): connects to the paired engine on its own and serves the
//    `browser` tools, so an agent can drive the browser while the side panel is closed. It cannot
//    open the side panel itself (that needs a user gesture); it does not need to.
import { startBridge } from './bridge.js';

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

// Listeners must be registered synchronously at the top level so a restarted worker receives its events.
startBridge();
