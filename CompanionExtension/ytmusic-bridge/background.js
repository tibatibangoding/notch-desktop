const ext = (typeof browser !== "undefined" && browser?.runtime) ? browser : chrome;
const DEFAULT_PORT = 7842;
const REQUEST_TIMEOUT_MS = 1500;
const COMMAND_TIMEOUT_MS = 25000;
const TAB_HEARTBEAT_TTL_MS = 10000;
const RETRY_BACKOFF_MS = 1500;
const EMPTY_POLL_FLOOR_MS = 250;

let activeTabId = null;
let lastTabHeartbeatAt = 0;
let commandLoopRunning = false;
let commandLoopAbort = null;
let cachedConfig = null;
let configLoadPromise = null;
const tabStates = new Map(); // tabId -> { isPlaying: boolean, updatedAt: number }

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function readStorageArea(area, defaults) {
  return new Promise((resolve, reject) => {
    if (!area || typeof area.get !== "function") {
      reject(new Error("Storage area unavailable"));
      return;
    }
    try {
      let settled = false;
      const result = area.get(defaults, (items) => {
        if (settled) return;
        settled = true;
        if (ext.runtime?.lastError) {
          reject(ext.runtime.lastError);
          return;
        }
        resolve(items || defaults);
      });
      if (typeof result?.then === "function") {
        result.then(
          (items) => {
            if (settled) return;
            settled = true;
            resolve(items || defaults);
          },
          (error) => {
            if (settled) return;
            settled = true;
            reject(error);
          }
        );
      }
    } catch (error) {
      reject(error);
    }
  });
}

function normalizeConfig(stored) {
  const parsed = parseInt(String(stored?.port), 10);
  const port = Number.isInteger(parsed) && parsed > 0 && parsed <= 65535
    ? parsed
    : DEFAULT_PORT;
  const token = typeof stored?.token === "string" ? stored.token.trim() : "";
  return { port, token };
}

async function loadConfigFromStorage() {
  const defaults = { port: DEFAULT_PORT, token: "" };
  try {
    if (ext?.storage?.sync) {
      const stored = await readStorageArea(ext.storage.sync, defaults);
      return normalizeConfig(stored);
    }
  } catch (_) {
    // Temporary add-ons in Zen/Firefox may not provide sync storage; fall back to local.
  }

  try {
    if (ext?.storage?.local) {
      const stored = await readStorageArea(ext.storage.local, defaults);
      return normalizeConfig(stored);
    }
  } catch (_) {
    // Fall back to defaults.
  }

  return defaults;
}

async function getConfig() {
  if (cachedConfig) {
    return cachedConfig;
  }
  if (!configLoadPromise) {
    configLoadPromise = loadConfigFromStorage()
      .then((config) => {
        cachedConfig = config;
        return config;
      })
      .finally(() => {
        configLoadPromise = null;
      });
  }
  return configLoadPromise;
}

if (ext?.storage?.onChanged?.addListener) {
  ext.storage.onChanged.addListener((changes, areaName) => {
    if (areaName !== "sync" && areaName !== "local") {
      return;
    }
    if (!changes || (!("port" in changes) && !("token" in changes))) {
      return;
    }
    const base = cachedConfig || { port: DEFAULT_PORT, token: "" };
    cachedConfig = normalizeConfig({
      port: "port" in changes ? changes.port.newValue : base.port,
      token: "token" in changes ? changes.token.newValue : base.token
    });
  });
}

function selectActiveTabId(now = Date.now()) {
  let bestPlayingId = null;
  let bestPlayingAt = -1;
  let bestRecentId = null;
  let bestRecentAt = -1;

  for (const [tabId, state] of tabStates.entries()) {
    if (now - state.updatedAt >= TAB_HEARTBEAT_TTL_MS * 2) {
      tabStates.delete(tabId);
      continue;
    }
    if (state.isPlaying && state.updatedAt > bestPlayingAt) {
      bestPlayingId = tabId;
      bestPlayingAt = state.updatedAt;
    }
    if (state.updatedAt > bestRecentAt) {
      bestRecentId = tabId;
      bestRecentAt = state.updatedAt;
    }
  }

  return bestPlayingId !== null ? bestPlayingId : bestRecentId;
}

if (ext?.tabs?.onRemoved?.addListener) {
  ext.tabs.onRemoved.addListener((tabId) => {
    tabStates.delete(tabId);
    if (activeTabId === tabId) {
      activeTabId = selectActiveTabId();
    }
  });
}

async function forwardState(payload) {
  const { port, token } = await getConfig();
  const endpoint = `http://127.0.0.1:${port}/api/v1/media/ytmusic`;
  const headers = {
    "Content-Type": "application/json"
  };
  if (token.length > 0) {
    headers["Authorization"] = `Bearer ${token}`;
  }
  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);

  try {
    const response = await fetch(endpoint, {
      method: "POST",
      headers,
      body: JSON.stringify(payload),
      signal: controller.signal
    });

    if (!response.ok) {
      return { commands: [] };
    }

    const data = await response.json().catch(() => null);
    if (Array.isArray(data)) {
      return { commands: data.filter((item) => typeof item === "string") };
    }
    if (data && Array.isArray(data.commands)) {
      return { commands: data.commands.filter((item) => typeof item === "string") };
    }
    return { commands: [] };
  } catch (_) {
    // Desktop app may be offline or restarting; stay silent to avoid console noise.
    return { commands: [] };
  } finally {
    clearTimeout(timeoutId);
  }
}

function pushCommandsToActiveTab(commands) {
  const targetTabId = selectActiveTabId() ?? activeTabId;
  if (targetTabId === null || !Array.isArray(commands) || commands.length === 0) {
    return;
  }
  activeTabId = targetTabId;
  const message = { type: "ytmusic_execute", commands };
  try {
    const result = (typeof browser !== "undefined" && ext === browser)
      ? ext.tabs.sendMessage(targetTabId, message)
      : ext.tabs.sendMessage(targetTabId, message, () => {
          // Ignore closed-tab or unloaded-content-script errors.
          void ext.runtime?.lastError;
        });
    if (typeof result?.then === "function") {
      result.catch(() => {});
    }
  } catch (_) {
    // Tab may have closed or navigated away.
  }
}

async function runCommandLongPoll() {
  if (commandLoopRunning) return;
  commandLoopRunning = true;

  try {
    while (Date.now() - lastTabHeartbeatAt < TAB_HEARTBEAT_TTL_MS) {
      const { port, token } = await getConfig();
      const endpoint = `http://127.0.0.1:${port}/api/v1/media/ytmusic/commands`;
      const headers = {};
      if (token.length > 0) {
        headers["Authorization"] = `Bearer ${token}`;
      }

      const controller = new AbortController();
      commandLoopAbort = controller;
      const timeoutId = setTimeout(() => controller.abort(), COMMAND_TIMEOUT_MS);
      const startedAt = Date.now();
      let shouldBackoff = false;
      let receivedEmptyOK = false;

      try {
        const response = await fetch(endpoint, {
          method: "GET",
          headers,
          signal: controller.signal
        });

        if (!response.ok) {
          shouldBackoff = true;
        } else {
          const data = await response.json().catch(() => null);
          const commands = data && Array.isArray(data.commands)
            ? data.commands.filter((item) => typeof item === "string")
            : [];
          if (commands.length > 0) {
            pushCommandsToActiveTab(commands);
          } else {
            receivedEmptyOK = true;
          }
        }
      } catch (_) {
        // Desktop app may be offline or restarting; back off gently to avoid CPU spam.
        shouldBackoff = true;
      } finally {
        clearTimeout(timeoutId);
        if (commandLoopAbort === controller) {
          commandLoopAbort = null;
        }
      }

      if (Date.now() - lastTabHeartbeatAt >= TAB_HEARTBEAT_TTL_MS) {
        break;
      }
      if (shouldBackoff) {
        await sleep(RETRY_BACKOFF_MS);
      } else if (receivedEmptyOK) {
        const elapsed = Date.now() - startedAt;
        if (elapsed < EMPTY_POLL_FLOOR_MS) {
          await sleep(EMPTY_POLL_FLOOR_MS - elapsed);
        }
      }
    }
  } finally {
    commandLoopRunning = false;
    commandLoopAbort = null;
  }
}

function ensureCommandLongPoll() {
  if (!commandLoopRunning) {
    runCommandLongPoll();
  }
}

ext.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message || message.type !== "ytmusic_state") {
    return false;
  }

  const now = Date.now();
  if (sender?.tab?.id !== undefined && sender.tab.id !== null) {
    tabStates.set(sender.tab.id, {
      isPlaying: Boolean(message.payload?.isPlaying),
      updatedAt: now
    });
    activeTabId = selectActiveTabId(now);
  }
  lastTabHeartbeatAt = now;
  ensureCommandLongPoll();

  forwardState(message.payload)
    .then((result) => sendResponse(result))
    .catch(() => sendResponse({ commands: [] }));

  return true;
});
