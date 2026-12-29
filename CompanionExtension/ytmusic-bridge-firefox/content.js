(() => {
  const ext = (typeof browser !== "undefined" && browser?.runtime) ? browser : chrome;
  const POLL_INTERVAL_MS = 2000;
  const PAUSED_KEEPALIVE_MS = 10000;
  const VIDEO_EVENTS = ["play", "pause", "seeked", "loadedmetadata", "durationchange"];
  let intervalId = null;
  let syncTimerId = null;
  let observedVideo = null;
  let lastSentSignature = "";
  let lastSentAt = 0;

  function cleanText(value) {
    return typeof value === "string" ? value.trim() : "";
  }

  function isUsableArtworkURL(url) {
    const cleaned = cleanText(url);
    return Boolean(cleaned) && !cleaned.toLowerCase().startsWith("data:");
  }

  function pickArtworkURL(metadata) {
    if (!metadata || !Array.isArray(metadata.artwork) || metadata.artwork.length === 0) {
      return null;
    }
    const sorted = [...metadata.artwork].sort((a, b) => {
      const aWidth = parseInt(String(a.sizes || "0").split("x")[0], 10) || 0;
      const bWidth = parseInt(String(b.sizes || "0").split("x")[0], 10) || 0;
      return bWidth - aWidth;
    });
    for (const candidate of sorted) {
      if (isUsableArtworkURL(candidate?.src)) {
        return cleanText(candidate.src);
      }
    }
    return null;
  }

  function parseByline(rawByline) {
    const text = cleanText(rawByline);
    if (!text) return { artist: "", album: "" };

    const parts = text
      .split(/\s*[•·]\s*/)
      .map((part) => part.trim())
      .filter(Boolean);

    const artist = parts[0] || "";
    const second = parts[1] || "";
    const isYearOnly = /^\d{4}$/.test(second);
    const album = second && !isYearOnly ? second : "";
    return { artist, album };
  }

  function pickDOMArtworkURL() {
    const selectors = [
      "ytmusic-player-bar img.image",
      "#song-image img"
    ];
    for (const selector of selectors) {
      const img = document.querySelector(selector);
      const src = img?.src || img?.getAttribute?.("src") || "";
      if (isUsableArtworkURL(src)) {
        return cleanText(src);
      }
    }
    return null;
  }

  function scheduleImmediateSync(delayMs = 50) {
    if (syncTimerId !== null) {
      window.clearTimeout(syncTimerId);
    }
    syncTimerId = window.setTimeout(() => {
      syncTimerId = null;
      pollAndSync(true);
    }, delayMs);
  }

  function onVideoEvent() {
    scheduleImmediateSync(50);
  }

  function detachVideoListeners() {
    if (!observedVideo) return;
    for (const eventName of VIDEO_EVENTS) {
      observedVideo.removeEventListener(eventName, onVideoEvent);
    }
    observedVideo = null;
  }

  function attachVideoListeners(video) {
    if (video === observedVideo) return;
    detachVideoListeners();
    if (!video) return;
    observedVideo = video;
    for (const eventName of VIDEO_EVENTS) {
      video.addEventListener(eventName, onVideoEvent);
    }
  }

  function buildPayload() {
    const video = document.querySelector("video");
    attachVideoListeners(video);
    const mediaSessionMeta =
      navigator.mediaSession && navigator.mediaSession.metadata
        ? navigator.mediaSession.metadata
        : null;

    let title = cleanText(mediaSessionMeta?.title);
    let artist = cleanText(mediaSessionMeta?.artist);
    let album = cleanText(mediaSessionMeta?.album);
    let artworkURL = pickArtworkURL(mediaSessionMeta);

    if (!title) {
      const titleEl = document.querySelector(".title.ytmusic-player-bar");
      title = cleanText(titleEl?.textContent);
    }

    if (!artist || !album) {
      const bylineEl = document.querySelector(".byline.ytmusic-player-bar");
      const parsed = parseByline(bylineEl?.textContent);
      if (!artist && parsed.artist) {
        artist = parsed.artist;
      }
      if (!album && parsed.album) {
        album = parsed.album;
      }
    }

    if (!artworkURL) {
      artworkURL = pickDOMArtworkURL();
    }

    if (!title) {
      const fallbackTitle = cleanText(document.title).replace(/\s*[-–—|]\s*YouTube Music$/i, "");
      if (fallbackTitle && fallbackTitle.toLowerCase() !== "youtube music") {
        title = fallbackTitle;
      }
    }

    const duration = video && Number.isFinite(video.duration) && video.duration > 0 ? video.duration : 0;
    const position = video && Number.isFinite(video.currentTime) && video.currentTime >= 0 ? video.currentTime : 0;
    const isPlaying = video ? !video.paused && !video.ended : false;

    return {
      title: title || null,
      artist: artist || null,
      album: album || null,
      artworkURL: artworkURL || null,
      duration,
      position,
      isPlaying,
      tabURL: window.location.href,
      timestamp: Date.now() / 1000
    };
  }

  function payloadSignature(payload) {
    return [
      payload.title || "",
      payload.artist || "",
      payload.album || "",
      payload.artworkURL || "",
      Math.round((payload.duration || 0) * 10),
      Math.round((payload.position || 0) * 10),
      payload.isPlaying ? "1" : "0",
      payload.tabURL || ""
    ].join("\x1f");
  }

  function executeCommand(command) {
    if (typeof command !== "string") return;

    const normalized = command.trim();
    const video = document.querySelector("video");
    const playPauseBtn = document.querySelector(".play-pause-button");
    const nextBtn = document.querySelector(".next-button");
    const prevBtn = document.querySelector(".previous-button");

    if (normalized === "play_pause") {
      if (playPauseBtn) {
        playPauseBtn.click();
      } else if (video) {
        if (video.paused) {
          video.play().catch(() => {});
        } else {
          video.pause();
        }
      }
      return;
    }

    if (normalized === "play") {
      if (video && video.paused) {
        video.play().catch(() => {});
      } else if (playPauseBtn && !video) {
        playPauseBtn.click();
      }
      return;
    }

    if (normalized === "pause") {
      if (video && !video.paused) {
        video.pause();
      } else if (playPauseBtn && !video) {
        playPauseBtn.click();
      }
      return;
    }

    if (normalized === "next") {
      if (nextBtn) nextBtn.click();
      return;
    }

    if (normalized === "previous") {
      if (prevBtn) prevBtn.click();
      return;
    }

    if (normalized.startsWith("seek:")) {
      const target = parseFloat(normalized.slice(5));
      if (video && Number.isFinite(target)) {
        const upper = Number.isFinite(video.duration) && video.duration > 0 ? video.duration : target;
        video.currentTime = Math.max(0, Math.min(upper, target));
      }
    }
  }

  function pollAndSync(force = false) {
    if (!ext?.runtime?.id) {
      stopPolling();
      return;
    }

    const payload = buildPayload();
    const now = Date.now();
    const signature = payloadSignature(payload);

    if (!force && !payload.isPlaying && signature === lastSentSignature && now - lastSentAt < PAUSED_KEEPALIVE_MS) {
      return;
    }

    lastSentSignature = signature;
    lastSentAt = now;

    let handled = false;
    const handleResponse = (response) => {
      if (handled) return;
      handled = true;
      if (ext.runtime?.lastError) {
        return;
      }
      const commands = response && Array.isArray(response.commands) ? response.commands : [];
      for (const command of commands) {
        executeCommand(command);
      }
    };

    try {
      const result = ext.runtime.sendMessage(
        { type: "ytmusic_state", payload },
        handleResponse
      );
      if (typeof result?.then === "function") {
        result.then(handleResponse).catch(() => {});
      }
    } catch (_) {
      stopPolling();
    }
  }

  function handleRuntimeMessage(message) {
    if (!message || message.type !== "ytmusic_execute") {
      return false;
    }
    const commands = Array.isArray(message.commands) ? message.commands : [];
    if (commands.length > 0) {
      for (const command of commands) {
        executeCommand(command);
      }
      scheduleImmediateSync(60);
    }
    return false;
  }

  function startPolling() {
    if (intervalId !== null) return;
    if (ext?.runtime?.onMessage?.addListener) {
      ext.runtime.onMessage.addListener(handleRuntimeMessage);
    }
    pollAndSync(true);
    intervalId = window.setInterval(() => pollAndSync(false), POLL_INTERVAL_MS);
  }

  function stopPolling() {
    if (intervalId !== null) {
      window.clearInterval(intervalId);
      intervalId = null;
    }
    if (syncTimerId !== null) {
      window.clearTimeout(syncTimerId);
      syncTimerId = null;
    }
    detachVideoListeners();
    if (ext?.runtime?.onMessage?.removeListener) {
      ext.runtime.onMessage.removeListener(handleRuntimeMessage);
    }
  }

  window.addEventListener("pagehide", stopPolling);
  window.addEventListener("beforeunload", stopPolling);
  window.addEventListener("pageshow", (event) => {
    if (event.persisted) {
      startPolling();
    }
  });

  startPolling();
})();
