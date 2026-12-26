export interface CameraStatusSnapshot {
  activeProfileId: string
  activeProfileName: string
  route: string
  resolution: string
  frameRate: number
  hdrMode: string
  isRecording: boolean
  isPaused: boolean
  canStartRecording: boolean
  orientation: string
  isLandscape: boolean
  isCapturingSpatial3D: boolean
  activeLens: string
  equivalentFocalLengthMm: number
  liveISO?: number | null
  liveShutterSpeedFormatted?: string | null
  lensApertureFNumber?: number | null
  thermalLevel: string
  estimatedSecondsUntilHot: number
  remainingRecordableSeconds: number
  mediaKind: "spatialVideo" | "spatialPhoto" | string
  exposureBiasEV: number
  isFocusLocked: boolean
  torchMode: "off" | "auto" | "on" | string
  appleNativeGuardrailMode: boolean
  previewBrightness: number
  isPreviewBrightnessLocked: boolean
  viewfinderPowerSavePhase: string
  isPreviewBlackoutActive: boolean
  isBlackoutScreenLocked: boolean
  autoLockDarkScreenEnabled: boolean
  autoDimScreenDuringRecording: boolean
  autoDisableEISForCooling: boolean
  doubleKnockToWakeEnabled: boolean
  blowToWakeEnabled: boolean
  autoSaveToPhotos: boolean
  language: string
  batteryLevel: number
  availableStorageGB: number
  zoomFactor: number
  supportsManualZoom: boolean
  supportsUltraWideZoom: boolean
  isDocked: boolean
  subjectTrackingEnabled: boolean
  isSubjectPinned: boolean
  activeTrackedSubject?: string | null
  mcpWriteUnlocked: boolean
  mcpWriteUnlockRemainingSeconds: number
}

export interface CinemaStatus {
  shutterAngle?: string
  whiteBalancePreset?: string
  colorSpace?: string
}

export interface TrackedSubjectItem {
  id?: string
  label?: string
  category?: string
  regionKind?: string
  boundingBox?: { x: number; y: number; width: number; height: number }
  confidence?: number
}

export interface TrackerStatus {
  isEnabled: boolean
  isUserPinned?: boolean
  isReacquiring?: boolean
  activeTarget?: TrackedSubjectItem | null
  detectedSubjects: TrackedSubjectItem[]
}

export function isPhotoMediaKind(kind: string | undefined): boolean {
  return kind === "spatial-photo" || kind === "spatialPhoto" || kind === "photo"
}

export interface DockKitStatus {
  isDocked: boolean
  accessoryName?: string
  trackingMode?: string
  trackingButtonEnabled?: boolean
  yawDegrees?: number
  pitchDegrees?: number
}

export interface CombinedStatusPayload {
  service?: string
  version?: string
  localhostBypass?: boolean
  camera: CameraStatusSnapshot
  cinema: CinemaStatus
  tracker: TrackerStatus
  dockKit: DockKitStatus
}

export interface DiscoveredDevice {
  url: string
  online: boolean
  label: string
  version?: string
  writeUnlocked?: boolean
  localhostBypass?: boolean
  httpsPort?: number | null
  profile?: string
  orientation?: string
  battery?: string | null
  lastSeen?: number
}

export const CAPTURE_PROFILES = [
  {
    value: "route-a-1080p30-native",
    label: "Route A · 1080p 30 SDR（原廠防抖）",
    shortName: "Native 1080p 30fps",
    resolution: "1920x1080",
    frameRate: 30,
    hdrMode: "8-bit SDR",
  },
  {
    value: "route-b-4k30-hdr",
    label: "Route B · 4K 30 10-bit HLG HDR",
    shortName: "4K 30fps HDR",
    resolution: "3840x2160",
    frameRate: 30,
    hdrMode: "10-bit HLG HDR",
  },
  {
    value: "route-b-1080p60-hdr",
    label: "Route B · 1080p 60 10-bit HLG HDR",
    shortName: "1080p 60fps HDR",
    resolution: "1920x1080",
    frameRate: 60,
    hdrMode: "10-bit HLG HDR",
  },
  {
    value: "route-b-4k30-sdr",
    label: "Route B · 4K 30 8-bit SDR",
    shortName: "4K 30fps SDR",
    resolution: "3840x2160",
    frameRate: 30,
    hdrMode: "8-bit SDR",
  },
] as const

export function createInitialDemoStatus(): CombinedStatusPayload {
  return {
    service: "cameraduo-demo",
    version: "1.6.0",
    localhostBypass: false,
    camera: {
      activeProfileId: "route-a-1080p30-native",
      activeProfileName: "Native 1080p 30fps",
      route: "route-a-native",
      resolution: "1920x1080",
      frameRate: 30,
      hdrMode: "8-bit SDR",
      isRecording: false,
      isPaused: false,
      canStartRecording: true,
      orientation: "landscapeLeft",
      isLandscape: true,
      isCapturingSpatial3D: true,
      activeLens: "wide-1.0x",
      equivalentFocalLengthMm: 24,
      liveISO: 125,
      liveShutterSpeedFormatted: "1/60s",
      lensApertureFNumber: 1.78,
      thermalLevel: "nominal",
      estimatedSecondsUntilHot: 1620,
      remainingRecordableSeconds: 2160,
      mediaKind: "spatial-video",
      exposureBiasEV: 0,
      isFocusLocked: false,
      torchMode: "off",
      appleNativeGuardrailMode: false,
      previewBrightness: 1.0,
      isPreviewBrightnessLocked: false,
      viewfinderPowerSavePhase: "awake",
      isPreviewBlackoutActive: false,
      isBlackoutScreenLocked: false,
      autoLockDarkScreenEnabled: false,
      autoDimScreenDuringRecording: true,
      autoDisableEISForCooling: true,
      doubleKnockToWakeEnabled: false,
      blowToWakeEnabled: false,
      autoSaveToPhotos: true,
      language: "zh-Hant",
      batteryLevel: 0.86,
      availableStorageGB: 64.2,
      zoomFactor: 1.0,
      supportsManualZoom: true,
      supportsUltraWideZoom: true,
      isDocked: true,
      subjectTrackingEnabled: true,
      isSubjectPinned: false,
      activeTrackedSubject: "Person",
      mcpWriteUnlocked: true,
      mcpWriteUnlockRemainingSeconds: 900,
    },
    cinema: {
      shutterAngle: "auto",
      whiteBalancePreset: "auto",
      colorSpace: "rec709",
    },
    tracker: {
      isEnabled: true,
      detectedSubjects: [
        {
          label: "Person",
          category: "face",
          boundingBox: { x: 0.42, y: 0.24, width: 0.16, height: 0.36 },
          confidence: 0.96,
        },
      ],
    },
    dockKit: {
      isDocked: true,
      accessoryName: "Insta360 Flow 3 Pro (Demo)",
      trackingMode: "custom-stereo-tracking",
      trackingButtonEnabled: true,
    },
  }
}

export function normalizeBaseUrl(raw: string): string {
  let s = (raw || "").trim().replace(/\/+$/, "")
  if (!s) return ""
  if (!/^https?:\/\//i.test(s)) s = "http://" + s
  return s
}

export function isLoopbackHost(urlStr: string): boolean {
  try {
    const u = new URL(urlStr)
    return (
      u.hostname === "localhost" ||
      u.hostname === "127.0.0.1" ||
      u.hostname === "[::1]"
    )
  } catch {
    return false
  }
}

export function isLocalhostWebapp(): boolean {
  const h = (window.location.hostname || "").toLowerCase()
  return h === "localhost" || h === "127.0.0.1" || h === "[::1]" || h === "::1"
}

export function formatMMSS(sec: number): string {
  const s = Math.max(0, Math.floor(sec))
  const m = String(Math.floor(s / 60)).padStart(2, "0")
  const r = String(s % 60).padStart(2, "0")
  return `${m}:${r}`
}

export function getRememberedDevices(): DiscoveredDevice[] {
  try {
    const raw = localStorage.getItem("cameraduo.remote.knownDevices")
    const arr = raw ? JSON.parse(raw) : []
    return Array.isArray(arr) ? arr : []
  } catch {
    return []
  }
}

export function rememberDiscoveredDevice(device: DiscoveredDevice): void {
  const existing = getRememberedDevices().filter((d) => d.url !== device.url)
  const next = [
    {
      url: device.url,
      label: device.label || "Camera Duo iPhone",
      online: false,
      lastSeen: Date.now(),
    },
    ...existing,
  ].slice(0, 8)
  try {
    localStorage.setItem("cameraduo.remote.knownDevices", JSON.stringify(next))
  } catch {}
}

export async function detectLocalSubnetViaWebRTC(): Promise<string | null> {
  if (typeof RTCPeerConnection === "undefined") return null
  return new Promise((resolve) => {
    let settled = false
    const pc = new RTCPeerConnection({ iceServers: [] })
    const done = (val: string | null) => {
      if (settled) return
      settled = true
      try {
        pc.close()
      } catch {}
      resolve(val)
    }
    const timer = window.setTimeout(() => done(null), 700)
    pc.onicecandidate = (e) => {
      const cand = e.candidate?.candidate || ""
      const m = cand.match(
        /\b((?:192\.168|10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3})\.\d{1,3}\b/
      )
      if (m) {
        window.clearTimeout(timer)
        done(m[1])
      }
    }
    try {
      pc.createDataChannel("discover")
      pc.createOffer()
        .then((o) => pc.setLocalDescription(o))
        .catch(() => done(null))
    } catch {
      window.clearTimeout(timer)
      done(null)
    }
  })
}

async function safeLocalFetch(url: string, signal?: AbortSignal): Promise<Response> {
  const isLoopback = isLoopbackHost(url)
  const attempts: Array<RequestInit & { targetAddressSpace?: string }> = [
    { method: "GET", mode: "cors", signal },
    {
      method: "GET",
      mode: "cors",
      signal,
      targetAddressSpace: isLoopback ? "loopback" : "local",
    },
    {
      method: "GET",
      mode: "cors",
      signal,
      targetAddressSpace: isLoopback ? "loopback" : "private",
    },
  ]
  let lastErr: unknown = null
  for (const opts of attempts) {
    if (signal?.aborted) throw new DOMException("Aborted", "AbortError")
    try {
      return await fetch(url, opts as RequestInit)
    } catch (err) {
      lastErr = err
      if ((err as { name?: string })?.name === "AbortError") throw err
    }
  }
  throw lastErr || new Error("Unreachable")
}

export type ProbeResult =
  | DiscoveredDevice
  | { blockedMixedContent: true; url: string }
  | null

export async function probeCameraDuoDevice(
  baseUrl: string,
  signal?: AbortSignal
): Promise<ProbeResult> {
  const url = normalizeBaseUrl(baseUrl)
  if (!url) return null
  const startedAt = performance.now()
  const timeoutCtrl = new AbortController()
  const timer = window.setTimeout(() => timeoutCtrl.abort(), 900)
  const onOuterAbort = () => timeoutCtrl.abort()
  signal?.addEventListener("abort", onOuterAbort, { once: true })

  try {
    const res = await safeLocalFetch(`${url}/health`, timeoutCtrl.signal)
    if (!res.ok) return null
    const health = await res.json()
    if (!health || health.ok !== true) return null
    let stateInfo: Partial<CameraStatusSnapshot> | null = null
    try {
      const stRes = await safeLocalFetch(`${url}/state`, timeoutCtrl.signal)
      if (stRes.ok) stateInfo = await stRes.json()
    } catch {}
    return {
      url,
      online: true,
      label: health.service || "Camera Duo",
      version: health.version || "",
      writeUnlocked: Boolean(health.writeAccessUnlocked),
      localhostBypass: Boolean(health.localhostBypass),
      httpsPort: Number(health.httpsPort || 0) || null,
      profile: stateInfo?.activeProfileName || "Camera Duo",
      orientation: stateInfo?.isLandscape ? "橫向 3D" : "直向 2D",
      battery:
        typeof stateInfo?.batteryLevel === "number" && stateInfo.batteryLevel >= 0
          ? `${Math.round(stateInfo.batteryLevel * 100)}%`
          : null,
    }
  } catch (err) {
    const elapsed = performance.now() - startedAt
    if (
      window.location.protocol === "https:" &&
      url.startsWith("http://") &&
      !isLoopbackHost(url) &&
      elapsed < 35 &&
      (err as { name?: string })?.name === "TypeError"
    ) {
      return { blockedMixedContent: true, url }
    }
    return null
  } finally {
    window.clearTimeout(timer)
    signal?.removeEventListener("abort", onOuterAbort)
  }
}

export function applyDemoMutation(
  prev: CombinedStatusPayload,
  payload: Record<string, unknown>
): { next: CombinedStatusPayload; logLine: string; startedRecording?: boolean; stoppedRecording?: boolean } {
  const next: CombinedStatusPayload = structuredClone(prev)
  const c = next.camera
  const action = String(payload.action || "")
  let logLine = `[Demo] ${action}`
  let startedRecording = false
  let stoppedRecording = false

  switch (action) {
    case "start_recording":
      c.isRecording = true
      c.isPaused = false
      c.supportsManualZoom = !c.isCapturingSpatial3D
      c.supportsUltraWideZoom = !c.isCapturingSpatial3D
      startedRecording = true
      logLine = `[Demo] 開始錄影（${c.isCapturingSpatial3D ? "Vision Pro 3D" : "2D"} @ ${c.zoomFactor.toFixed(1)}×）`
      break
    case "stop_recording":
      c.isRecording = false
      c.isPaused = false
      c.isPreviewBlackoutActive = false
      c.isBlackoutScreenLocked = false
      c.viewfinderPowerSavePhase = "awake"
      c.previewBrightness = 1.0
      c.supportsManualZoom = !(c.appleNativeGuardrailMode && c.isLandscape)
      c.supportsUltraWideZoom = c.supportsManualZoom
      stoppedRecording = true
      logLine = "[Demo] 停止並封裝 2s 分段 .mov 存入 Apple 照片"
      break
    case "pause_or_resume":
      if (c.isRecording) {
        c.isRecording = false
        c.isPaused = true
        logLine = "[Demo] 已暫停錄影"
      } else if (c.isPaused) {
        c.isRecording = true
        c.isPaused = false
        logLine = "[Demo] 已恢復錄影"
      }
      break
    case "photo":
      logLine = `[Demo] 已拍攝 ${c.isCapturingSpatial3D ? "12MP StereoPair 3D 空間照片" : "12MP 2D 照片"}`
      break
    case "zoom": {
      if (!c.supportsManualZoom) break
      const z = Math.min(
        10,
        Math.max(
          c.supportsUltraWideZoom ? 0.5 : 1.0,
          Number(payload.zoomFactor) || 1.0
        )
      )
      c.zoomFactor = Math.round(z * 10) / 10
      c.equivalentFocalLengthMm = Math.round(24 * c.zoomFactor)
      c.activeLens =
        c.zoomFactor < 0.99 ? "ultra-wide-0.5x" : `wide-${c.zoomFactor.toFixed(1)}x`
      if (!c.isRecording && !c.isPaused) {
        c.isCapturingSpatial3D =
          c.isLandscape && Math.abs(c.zoomFactor - 1.0) <= 0.02
      }
      logLine = `[Demo] 變焦至 ${c.zoomFactor.toFixed(1)}×（${c.isCapturingSpatial3D ? "3D 空間" : "2D"}）`
      break
    }
    case "profile": {
      const found = CAPTURE_PROFILES.find((p) => p.value === payload.profileId)
      if (found) {
        c.activeProfileId = found.value
        c.activeProfileName = found.shortName
        c.resolution = found.resolution
        c.frameRate = found.frameRate
        c.hdrMode = found.hdrMode
        logLine = `[Demo] 切換規格：${found.shortName}`
      }
      break
    }
    case "controls":
      if (typeof payload.previewBrightness === "number") {
        c.previewBrightness = payload.previewBrightness
        c.isPreviewBlackoutActive = payload.previewBrightness <= 0.02
        c.viewfinderPowerSavePhase = c.isPreviewBlackoutActive
          ? "alwaysOn"
          : "awake"
        c.isPreviewBrightnessLocked = !c.isPreviewBlackoutActive
      }
      if (typeof payload.viewfinderBlackout === "boolean") {
        c.isPreviewBlackoutActive = payload.viewfinderBlackout
        c.viewfinderPowerSavePhase = payload.viewfinderBlackout
          ? "alwaysOn"
          : "awake"
        if (!payload.viewfinderBlackout) {
          c.isBlackoutScreenLocked = false
          c.previewBrightness = 1.0
        } else {
          c.previewBrightness = 0.0
        }
      }
      if (typeof payload.blackoutScreenLocked === "boolean") {
        c.isBlackoutScreenLocked = payload.blackoutScreenLocked
        c.isPreviewBlackoutActive = payload.blackoutScreenLocked
        c.viewfinderPowerSavePhase = payload.blackoutScreenLocked
          ? "alwaysOn"
          : "awake"
      }
      if (typeof payload.exposureBiasEV === "number") {
        c.exposureBiasEV = payload.exposureBiasEV
      }
      if (typeof payload.lockFocus === "boolean") {
        c.isFocusLocked = payload.lockFocus
      }
      if (typeof payload.appleNativeGuardrailMode === "boolean") {
        c.appleNativeGuardrailMode = payload.appleNativeGuardrailMode
        if (payload.appleNativeGuardrailMode && c.isLandscape) {
          c.zoomFactor = 1.0
          c.isCapturingSpatial3D = true
          c.supportsManualZoom = false
          c.supportsUltraWideZoom = false
        } else if (!c.isRecording) {
          c.supportsManualZoom = true
          c.supportsUltraWideZoom = true
        }
      }
      if (typeof payload.torchMode === "string") c.torchMode = payload.torchMode
      if (typeof payload.mediaKind === "string") c.mediaKind = payload.mediaKind
      logLine = `[Demo] 觀景窗控制：${JSON.stringify(payload)}`
      break
    case "cinema":
      if (typeof payload.shutterAngle === "string") {
        next.cinema.shutterAngle = payload.shutterAngle
      }
      if (typeof payload.whiteBalancePreset === "string") {
        next.cinema.whiteBalancePreset = payload.whiteBalancePreset
      }
      if (typeof payload.colorSpace === "string") {
        next.cinema.colorSpace = payload.colorSpace
      }
      logLine = `[Demo] 電影參數：${JSON.stringify(payload)}`
      break
    case "track":
      if (typeof payload.enabled === "boolean") {
        c.subjectTrackingEnabled = payload.enabled
        next.tracker.isEnabled = payload.enabled
        if (!payload.enabled) c.isSubjectPinned = false
      }
      if (payload.clearPin === true) {
        c.isSubjectPinned = false
        next.tracker.activeTarget = null
      }
      if (typeof payload.pinX === "number" && typeof payload.pinY === "number") {
        c.isSubjectPinned = true
        c.subjectTrackingEnabled = true
        next.tracker.isEnabled = true
        const box = {
          x: Math.max(0.05, Math.min(0.79, payload.pinX - 0.08)),
          y: Math.max(0.05, Math.min(0.58, payload.pinY - 0.18)),
          width: 0.16,
          height: 0.36,
        }
        const pinnedTarget: TrackedSubjectItem = {
          id: "pinned-target",
          label: "Target",
          category: "face",
          boundingBox: box,
          confidence: 0.98,
        }
        next.tracker.activeTarget = pinnedTarget
        if (next.tracker.detectedSubjects[0]) {
          next.tracker.detectedSubjects[0].boundingBox = box
        }
      }
      logLine = `[Demo] AI 追蹤：${JSON.stringify(payload)}`
      break
    case "dockkit":
      logLine = `[Demo] DockKit 雲台：${String(payload.gimbalAction || "update")}`
      break
    case "settings":
      Object.entries(payload).forEach(([k, v]) => {
        if (k !== "action" && k in c) {
          ;(c as unknown as Record<string, unknown>)[k] = v
        }
      })
      logLine = `[Demo] App 設定同步：${JSON.stringify(payload)}`
      break
    case "demo_rotate":
      c.isLandscape = !c.isLandscape
      c.orientation = c.isLandscape ? "landscapeLeft" : "portrait"
      if (!c.isRecording && !c.isPaused) {
        c.isCapturingSpatial3D =
          c.isLandscape && Math.abs(c.zoomFactor - 1.0) <= 0.02
        c.supportsManualZoom = !(c.appleNativeGuardrailMode && c.isLandscape)
        c.supportsUltraWideZoom = c.supportsManualZoom
      }
      logLine = `[Demo] 旋轉模擬器至${c.isLandscape ? "橫向 16:9（Vision Pro 3D）" : "直向 9:16（Portrait 2D）"}`
      break
  }

  return { next, logLine, startedRecording, stoppedRecording }
}
