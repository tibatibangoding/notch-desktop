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
let lastDesktopStatus = {
  reachable: false,
  authError: false,
  lastSuccessAt: 0,
  lastError: null
};
let lastTrack = null;
const TRACK_TTL_MS = 20000;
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

function writeStorageArea(area, values) {
  return new Promise((resolve, reject) => {
    if (!area || typeof area.set !== "function") {
      reject(new Error("Storage area unavailable"));
      return;
    }
    try {
      let settled = false;
      const result = area.set(values, () => {
        if (settled) return;
        settled = true;
        if (ext.runtime?.lastError) {
          reject(ext.runtime.lastError);
          return;
        }
        resolve();
      });
      if (typeof result?.then === "function") {
        result.then(
          () => {
            if (settled) return;
            settled = true;
            resolve();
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
    if (ext?.storage?.local) {
      const localStored = await readStorageArea(ext.storage.local, { port: null, token: null });
      const hasLocalPort = localStored && localStored.port !== null && localStored.port !== undefined;
      const hasLocalToken = localStored && localStored.token !== null && localStored.token !== undefined;
      if (hasLocalPort || hasLocalToken) {
        return normalizeConfig(localStored);
      }
    }
  } catch (_) {
    // Fall back to sync storage or defaults.
  }

  try {
    if (ext?.storage?.sync) {
      const syncStored = await readStorageArea(ext.storage.sync, defaults);
      return normalizeConfig(syncStored);
    }
  } catch (_) {
    // Temporary add-ons in Zen/Firefox may not provide sync storage.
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
      if (response.status === 401 || response.status === 403) {
        lastDesktopStatus = {
          reachable: true,
          authError: true,
          lastSuccessAt: lastDesktopStatus.lastSuccessAt,
          lastError: "Invalid Bearer Token"
        };
      } else {
        lastDesktopStatus = {
          reachable: true,
          authError: false,
          lastSuccessAt: lastDesktopStatus.lastSuccessAt,
          lastError: `HTTP ${response.status}`
        };
      }
      return { commands: [] };
    }

    lastDesktopStatus = {
      reachable: true,
      authError: false,
      lastSuccessAt: Date.now(),
      lastError: null
    };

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
    lastDesktopStatus = {
      reachable: false,
      authError: false,
      lastSuccessAt: lastDesktopStatus.lastSuccessAt,
      lastError: "Desktop app unreachable"
    };
    return { commands: [] };
  } finally {
    clearTimeout(timeoutId);
  }
}

async function testDesktopConnection(overrideConfig = null) {
  const cfg = overrideConfig ? normalizeConfig(overrideConfig) : await getConfig();
  const endpoint = `http://127.0.0.1:${cfg.port}/health`;
  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);

  try {
    const response = await fetch(endpoint, {
      method: "GET",
      signal: controller.signal
    });

    if (!response.ok) {
      const errorText = `HTTP ${response.status}`;
      lastDesktopStatus = {
        reachable: true,
        authError: response.status === 401 || response.status === 403,
        lastSuccessAt: lastDesktopStatus.lastSuccessAt,
        lastError: errorText
      };
      return {
        reachable: true,
        service: null,
        version: null,
        port: cfg.port,
        authError: response.status === 401 || response.status === 403,
        error: errorText
      };
    }

    const data = await response.json().catch(() => null);
    const keepAuthError = overrideConfig === null && lastDesktopStatus.authError;
    lastDesktopStatus = {
      reachable: true,
      authError: keepAuthError,
      lastSuccessAt: keepAuthError ? lastDesktopStatus.lastSuccessAt : Date.now(),
      lastError: keepAuthError ? lastDesktopStatus.lastError : null
    };

    return {
      reachable: true,
      service: typeof data?.service === "string" ? data.service : null,
      version: typeof data?.version === "string" ? data.version : null,
      port: Number.isInteger(data?.port) ? data.port : cfg.port,
      authError: keepAuthError,
      error: keepAuthError ? lastDesktopStatus.lastError : null
    };
  } catch (_) {
    lastDesktopStatus = {
      reachable: false,
      authError: false,
      lastSuccessAt: lastDesktopStatus.lastSuccessAt,
      lastError: "Desktop app unreachable"
    };
    return {
      reachable: false,
      service: null,
      version: null,
      port: cfg.port,
      authError: false,
      error: "Desktop app unreachable"
    };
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
          if (response.status === 401 || response.status === 403) {
            lastDesktopStatus = {
              reachable: true,
              authError: true,
              lastSuccessAt: lastDesktopStatus.lastSuccessAt,
              lastError: "Invalid Bearer Token"
            };
          }
          shouldBackoff = true;
        } else {
          lastDesktopStatus = {
            reachable: true,
            authError: false,
            lastSuccessAt: Date.now(),
            lastError: null
          };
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
  if (!message || typeof message.type !== "string") {
    return false;
  }

  if (message.type === "ytmusic_get_status") {
    getConfig()
      .then((config) => {
        const now = Date.now();
        const freshTrack = lastTrack && now - lastTrack.updatedAt < TRACK_TTL_MS ? lastTrack : null;
        sendResponse({
          config,
          desktop: lastDesktopStatus,
          track: freshTrack,
          activeTabCount: tabStates.size,
          lastTabHeartbeatAt
        });
      })
      .catch(() => {
        sendResponse({
          config: { port: DEFAULT_PORT, token: "" },
          desktop: lastDesktopStatus,
          track: null,
          activeTabCount: tabStates.size,
          lastTabHeartbeatAt
        });
      });
    return true;
  }

  if (message.type === "ytmusic_save_config") {
    const nextConfig = normalizeConfig({
      port: message.port,
      token: message.token
    });
    writeStorageArea(ext.storage?.local, nextConfig)
      .then(async () => {
        cachedConfig = nextConfig;
        if (commandLoopAbort) {
          commandLoopAbort.abort();
        }
        const health = await testDesktopConnection(nextConfig);
        sendResponse({
          ok: true,
          config: nextConfig,
          health
        });
      })
      .catch(() => {
        cachedConfig = nextConfig;
        testDesktopConnection(nextConfig)
          .then((health) => {
            sendResponse({
              ok: true,
              config: nextConfig,
              health
            });
          })
          .catch(() => {
            sendResponse({ ok: false, error: "Could not save settings" });
          });
      });
    return true;
  }

  if (message.type === "ytmusic_test_connection") {
    testDesktopConnection()
      .then((health) => sendResponse({ ok: true, health }))
      .catch(() => sendResponse({ ok: false, error: "Connection check failed" }));
    return true;
  }

  if (message.type !== "ytmusic_state") {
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
  const rawTitle = typeof message.payload?.title === "string" ? message.payload.title.trim() : "";
  if (rawTitle) {
    lastTrack = {
      title: rawTitle,
      artist: typeof message.payload?.artist === "string" ? message.payload.artist.trim() : "",
      album: typeof message.payload?.album === "string" ? message.payload.album.trim() : "",
      isPlaying: Boolean(message.payload?.isPlaying),
      updatedAt: now
    };
  } else {
    lastTrack = null;
  }
  lastTabHeartbeatAt = now;
  ensureCommandLongPoll();

  forwardState(message.payload)
    .then((result) => sendResponse(result))
    .catch(() => sendResponse({ commands: [] }));

  return true;
});
