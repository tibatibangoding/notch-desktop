(() => {
  const ext = (typeof browser !== "undefined" && browser?.runtime) ? browser : chrome;
  const DEFAULT_PORT = 7842;
  const HEARTBEAT_ACTIVE_MS = 12000;

  const statusBadge = document.getElementById("status-badge");
  const statusText = document.getElementById("status-text");
  const playbackPill = document.getElementById("playback-pill");
  const trackInfo = document.getElementById("track-info");
  const trackTitle = document.getElementById("track-title");
  const trackArtist = document.getElementById("track-artist");
  const trackEmpty = document.getElementById("track-empty");
  const openYTMBtn = document.getElementById("open-ytm-btn");
  const advancedPanel = document.getElementById("advanced-panel");
  const endpointSummary = document.getElementById("endpoint-summary");
  const configForm = document.getElementById("config-form");
  const portInput = document.getElementById("port-input");
  const tokenInput = document.getElementById("token-input");
  const toggleTokenBtn = document.getElementById("toggle-token-btn");
  const saveBtn = document.getElementById("save-btn");
  const resetBtn = document.getElementById("reset-btn");
  const feedbackBanner = document.getElementById("feedback-banner");

  let latestStatus = null;

  function sendRuntimeMessage(message) {
    return new Promise((resolve, reject) => {
      if (!ext?.runtime?.sendMessage) {
        reject(new Error("Runtime messaging unavailable"));
        return;
      }
      try {
        let settled = false;
        const result = ext.runtime.sendMessage(message, (response) => {
          if (settled) return;
          settled = true;
          if (ext.runtime?.lastError) {
            reject(ext.runtime.lastError);
            return;
          }
          resolve(response);
        });
        if (typeof result?.then === "function") {
          result.then(
            (response) => {
              if (settled) return;
              settled = true;
              resolve(response);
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

  function setBadge(variant, label) {
    statusBadge.classList.remove("badge-connected", "badge-standby", "badge-error", "badge-offline");
    statusBadge.classList.add(`badge-${variant}`);
    statusText.textContent = label;
  }

  function showFeedback(variant, message) {
    feedbackBanner.classList.remove("feedback-success", "feedback-warning", "feedback-error");
    feedbackBanner.classList.add(`feedback-${variant}`);
    feedbackBanner.textContent = message;
    feedbackBanner.hidden = false;
  }

  function hideFeedback() {
    feedbackBanner.hidden = true;
    feedbackBanner.textContent = "";
  }

  function setBusy(isBusy) {
    saveBtn.disabled = isBusy;
    resetBtn.disabled = isBusy;
    saveBtn.textContent = isBusy ? "Checking…" : "Save & Test";
  }

  function updateEndpointSummary(port, token) {
    const safePort = Number.isInteger(port) && port >= 1 && port <= 65535 ? port : DEFAULT_PORT;
    const hasToken = typeof token === "string" && token.trim().length > 0;
    endpointSummary.textContent = hasToken
      ? `127.0.0.1:${safePort} · Token`
      : `127.0.0.1:${safePort}`;
  }

  function renderStatus(status, healthOverride = null) {
    latestStatus = status || latestStatus;
    const desktop = healthOverride || latestStatus?.desktop || {
      reachable: false,
      authError: false
    };
    const heartbeatAt = Number(latestStatus?.lastTabHeartbeatAt || 0);
    const hasRecentTab = heartbeatAt > 0 && (Date.now() - heartbeatAt) < HEARTBEAT_ACTIVE_MS;

    if (desktop.authError) {
      setBadge("error", "Auth Error");
      advancedPanel.open = true;
      showFeedback("error", "Bearer token was rejected by Tiba Tiba Notch. Update it below and click Save & Test.");
    } else if (desktop.reachable && hasRecentTab) {
      setBadge("connected", "Connected");
    } else if (desktop.reachable) {
      setBadge("standby", "Standby");
    } else {
      setBadge("offline", "Offline");
    }

    const track = latestStatus?.track || null;
    if (track && typeof track.title === "string" && track.title.trim().length > 0) {
      trackInfo.hidden = false;
      trackEmpty.hidden = true;
      trackTitle.textContent = track.title.trim();

      const parts = [];
      if (typeof track.artist === "string" && track.artist.trim()) {
        parts.push(track.artist.trim());
      }
      if (typeof track.album === "string" && track.album.trim()) {
        parts.push(track.album.trim());
      }
      trackArtist.textContent = parts.length > 0 ? parts.join(" — ") : "YouTube Music";

      playbackPill.hidden = false;
      if (track.isPlaying) {
        playbackPill.textContent = "Playing";
        playbackPill.classList.add("is-playing");
      } else {
        playbackPill.textContent = "Paused";
        playbackPill.classList.remove("is-playing");
      }
    } else {
      trackInfo.hidden = true;
      trackEmpty.hidden = false;
      playbackPill.hidden = true;
      playbackPill.classList.remove("is-playing");
      trackTitle.textContent = "";
      trackArtist.textContent = "";
    }
  }

  function parsePortValue() {
    const raw = String(portInput.value || "").trim();
    if (!/^\d+$/.test(raw)) {
      return null;
    }
    const parsed = parseInt(raw, 10);
    if (!Number.isInteger(parsed) || parsed < 1 || parsed > 65535) {
      return null;
    }
    return parsed;
  }

  async function saveAndTestConfig(port, token, isReset = false) {
    hideFeedback();
    setBusy(true);
    try {
      const response = await sendRuntimeMessage({
        type: "ytmusic_save_config",
        port,
        token
      });

      if (!response || !response.ok) {
        showFeedback("error", response?.error || "Could not save settings. Please try again.");
        return;
      }

      portInput.value = String(response.config.port);
      tokenInput.value = response.config.token;
      updateEndpointSummary(response.config.port, response.config.token);
      const health = response.health || { reachable: false, authError: false };
      renderStatus(latestStatus, health);

      if (health.authError) {
        showFeedback("error", "Desktop app responded, but the Bearer token was rejected.");
      } else if (health.reachable) {
        const prefix = isReset ? "Reset to defaults. " : "Saved. ";
        const serviceLabel = health.service || "Tiba Tiba Notch";
        showFeedback("success", `${prefix}Connected to ${serviceLabel} on port ${health.port || response.config.port}.`);
      } else {
        const prefix = isReset ? "Reset to defaults. " : "Saved. ";
        showFeedback("warning", `${prefix}No response on 127.0.0.1:${response.config.port}. Launch Tiba Tiba Notch and check the port.`);
      }
    } catch (_) {
      showFeedback("error", "Extension background script did not respond. Reload the add-on.");
    } finally {
      setBusy(false);
    }
  }

  async function initialize() {
    try {
      const status = await sendRuntimeMessage({ type: "ytmusic_get_status" });
      if (status?.config) {
        const port = status.config.port || DEFAULT_PORT;
        const token = typeof status.config.token === "string" ? status.config.token : "";
        portInput.value = String(port);
        tokenInput.value = token;
        updateEndpointSummary(port, token);
      } else {
        updateEndpointSummary(DEFAULT_PORT, "");
      }
      renderStatus(status);
    } catch (_) {
      setBadge("offline", "Offline");
    }

    try {
      const check = await sendRuntimeMessage({ type: "ytmusic_test_connection" });
      if (check?.ok && check.health) {
        renderStatus(latestStatus, check.health);
      }
    } catch (_) {
      // Keep status returned by ytmusic_get_status.
    }
  }

  configForm.addEventListener("submit", (event) => {
    event.preventDefault();
    const port = parsePortValue();
    if (port === null) {
      showFeedback("error", "Enter a valid local port between 1 and 65535.");
      portInput.focus();
      return;
    }
    const token = String(tokenInput.value || "").trim();
    saveAndTestConfig(port, token, false);
  });

  resetBtn.addEventListener("click", () => {
    saveAndTestConfig(DEFAULT_PORT, "", true);
  });

  toggleTokenBtn.addEventListener("click", () => {
    const showing = tokenInput.type === "text";
    tokenInput.type = showing ? "password" : "text";
    toggleTokenBtn.textContent = showing ? "Show" : "Hide";
    toggleTokenBtn.setAttribute("aria-pressed", String(!showing));
  });

  openYTMBtn.addEventListener("click", () => {
    const targetURL = "https://music.youtube.com";
    try {
      if (ext?.tabs?.create) {
        const result = ext.tabs.create({ url: targetURL });
        if (typeof result?.then === "function") {
          result.catch(() => {});
        }
        window.close();
      }
    } catch (_) {
      // Ignore tab creation errors.
    }
  });

  document.addEventListener("DOMContentLoaded", initialize);
})();
