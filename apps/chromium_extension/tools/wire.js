// Engine wire shapes of the `browser` tool group, shared by the side-panel host (host_tools.js)
// and the background bridge (bridge.js). Only chrome.*-free code: safe in a service worker.
import { BROWSER_TOOLS } from './definitions.js';

export const BROWSER_IDS = new Set(BROWSER_TOOLS.map((t) => t.id));

/** A tool as `tool.register` expects it. */
export function toWire(t) {
  return {
    id: t.id,
    description: t.description,
    input_schema: t.input_schema,
    operation: t.operation,
    read_only: t.operation === 'read',
  };
}

/** The `data` of the `tool.register` frame for the browser group. */
export function browserGroupData() {
  return { group: 'browser', title: 'Browser', tools: BROWSER_TOOLS.map(toWire) };
}
