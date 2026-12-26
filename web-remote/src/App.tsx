import * as React from "react"
import {
  BatteryChargingIcon,
  ExternalLinkIcon,
  FlaskConicalIcon,
  GaugeIcon,
  HardDriveIcon,
  Link2Icon,
  MoonIcon,
  RadarIcon,
  ShieldCheckIcon,
  SlidersIcon,
  SunIcon,
  ThermometerIcon,
} from "lucide-react"

import { DiscoverDialog } from "@/components/DiscoverDialog"
import { GimbalJoystick } from "@/components/GimbalJoystick"
import { InspectorRail } from "@/components/InspectorRail"
import { ShutterDeck } from "@/components/ShutterDeck"
import { ViewfinderStage } from "@/components/ViewfinderStage"
import { Alert, AlertDescription } from "@/components/ui/alert"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import {
  Tooltip,
  TooltipContent,
  TooltipProvider,
  TooltipTrigger,
} from "@/components/ui/tooltip"
import {
  type CombinedStatusPayload,
  type DiscoveredDevice,
  applyDemoMutation,
  createInitialDemoStatus,
  isLocalhostWebapp,
  isLoopbackHost,
  isPhotoMediaKind,
  normalizeBaseUrl,
} from "@/lib/cameraApi"
import { cn } from "@/lib/utils"

interface BannerState {
  text: string
  localUrl?: string
}

export function App() {
  const [endpointInput, setEndpointInput] = React.useState("")
  const [baseUrl, setBaseUrl] = React.useState("")
  const [optionalToken, setOptionalToken] = React.useState("") // Memory-only; NEVER persisted
  const [connected, setConnected] = React.useState(false)
  const [demoMode, setDemoMode] = React.useState(false)
  const [localhostBypass, setLocalhostBypass] = React.useState(() =>
    isLocalhostWebapp()
  )
  const [status, setStatus] = React.useState<CombinedStatusPayload>(() =>
    createInitialDemoStatus()
  )
  const [previewUrl, setPreviewUrl] = React.useState<string | null>(null)
  const [previewFpsMs, setPreviewFpsMs] = React.useState("500")
  const [banner, setBanner] = React.useState<BannerState | null>(null)
  const [discoverOpen, setDiscoverOpen] = React.useState(false)
  const [connOpenMobile, setConnOpenMobile] = React.useState(false)
  const [theaterMode, setTheaterMode] = React.useState(false)
  const [recElapsedSec, setRecElapsedSec] = React.useState(0)
  const [logs, setLogs] = React.useState<string[]>([
    "準備就緒。點擊「搜尋裝置」探索區網 iPhone，或按「模擬器」立即體驗。",
  ])
  const [darkMode, setDarkMode] = React.useState(() =>
    typeof document !== "undefined"
      ? document.documentElement.classList.contains("dark")
      : true
  )

  const recStartMsRef = React.useRef<number | null>(null)
  const previewObjUrlRef = React.useRef<string | null>(null)
  const gimbalInFlightRef = React.useRef<AbortController | null>(null)
  const tokenRef = React.useRef("")
  const baseUrlRef = React.useRef("")

  tokenRef.current = optionalToken
  baseUrlRef.current = baseUrl

  const appendLog = React.useCallback((msg: string) => {
    const ts = new Date().toLocaleTimeString("en-GB", { hour12: false })
    setLogs((prev) => [`[${ts}] ${msg}`, ...prev].slice(0, 60))
  }, [])

  const toggleTheme = () => {
    setDarkMode((prev) => {
      const next = !prev
      document.documentElement.classList.toggle("dark", next)
      try {
        localStorage.setItem("cameraduo.remote.theme", next ? "dark" : "light")
      } catch {}
      return next
    })
  }

  const authHeaders = React.useCallback(
    (extra: Record<string, string> = {}) => {
      const h: Record<string, string> = { ...extra }
      if (tokenRef.current) h["Authorization"] = `Bearer ${tokenRef.current}`
      return h
    },
    []
  )

  const apiFetch = React.useCallback(
    async (
      path: string,
      options: RequestInit = {},
      overrideBase?: string
    ): Promise<Response> => {
      const root = overrideBase ?? baseUrlRef.current
      const res = await fetch(`${root}${path}`, {
        ...options,
        headers: authHeaders(
          (options.headers as Record<string, string> | undefined) || {}
        ),
      })
      if (!res.ok) {
        const text = await res.text().catch(() => "")
        let detail = text
        try {
          const parsed = JSON.parse(text)
          detail = parsed.error || parsed.message || text
        } catch {}
        throw new Error(`HTTP ${res.status}: ${detail || res.statusText}`)
      }
      return res
    },
    [authHeaders]
  )

  const pollStatus = React.useCallback(
    async (overrideBase?: string) => {
      const res = await apiFetch("/api/v1/status", {}, overrideBase)
      const data: CombinedStatusPayload = await res.json()
      setStatus(data)
      const isBypass = Boolean(data.localhostBypass) || isLocalhostWebapp()
      setLocalhostBypass(isBypass)
      setConnected(true)
      return data
    },
    [apiFetch]
  )

  const pollPreview = React.useCallback(async () => {
    if (demoMode || !connected || status.camera.isPreviewBlackoutActive) return
    try {
      const res = await apiFetch(`/api/v1/preview.jpg?t=${Date.now()}`)
      const blob = await res.blob()
      const nextUrl = URL.createObjectURL(blob)
      const prevUrl = previewObjUrlRef.current
      previewObjUrlRef.current = nextUrl
      setPreviewUrl(nextUrl)
      if (prevUrl) {
        window.setTimeout(() => URL.revokeObjectURL(prevUrl), 800)
      }
    } catch {
      // Transient 503 while camera is warming up or suspended
    }
  }, [apiFetch, connected, demoMode, status.camera.isPreviewBlackoutActive])

  const connectToEndpoint = React.useCallback(
    async (rawEndpoint?: string) => {
      const base = normalizeBaseUrl(rawEndpoint ?? endpointInput)
      if (!base) {
        appendLog("請輸入 iPhone Camera Duo 位址（例如 http://192.168.86.141:8790）")
        return false
      }
      setDemoMode(false)
      setBaseUrl(base)
      baseUrlRef.current = base
      setEndpointInput(base)
      try {
        localStorage.setItem("cameraduo.remote.lastEndpoint", base)
      } catch {}

      if (
        window.location.protocol === "https:" &&
        base.startsWith("http://") &&
        !isLoopbackHost(base)
      ) {
        let httpsAlt = `${base}/app`
        try {
          const u = new URL(base)
          httpsAlt = `https://${u.hostname}:8791/app`
        } catch {}
        setBanner({
          text: "在 HTTPS 頁面連線區網 HTTP 可能受瀏覽器限制；可直接開啟 iPhone Self-Signed HTTPS (:8791) 或本機頁。",
          localUrl: httpsAlt,
        })
      } else {
        setBanner(null)
      }

      appendLog(`連線 ${base}/api/v1/status …`)
      try {
        const data = await pollStatus(base)
        appendLog(
          `已連線 ${base}（${data.camera?.activeProfileName || "Camera Duo"}${data.localhostBypass || isLocalhostWebapp() ? " · Localhost 免授權" : ""}）`
        )
        setConnOpenMobile(false)
        return true
      } catch (err) {
        setConnected(false)
        const msg = err instanceof Error ? err.message : String(err)
        appendLog(`無法連線 ${base}：${msg}`)
        return false
      }
    },
    [appendLog, endpointInput, pollStatus]
  )

  const requestBiometricUnlock = React.useCallback(async () => {
    if (demoMode) {
      setStatus((prev) => ({
        ...prev,
        camera: {
          ...prev.camera,
          mcpWriteUnlocked: true,
          mcpWriteUnlockRemainingSeconds: 900,
        },
      }))
      appendLog("模擬器模式已授權寫入（15 分鐘）")
      return
    }
    if (isLocalhostWebapp() || localhostBypass) {
      setLocalhostBypass(true)
      appendLog("Localhost Webapp 模式已自動跳過 iPhone 授權彈窗（免 Token）")
      setBanner(null)
      return
    }
    const base = normalizeBaseUrl(endpointInput || baseUrl)
    if (!base) {
      appendLog("請先輸入或搜尋 iPhone 位址")
      return
    }
    setBaseUrl(base)
    baseUrlRef.current = base
    try {
      appendLog("正在觸發 iPhone Face ID / Touch ID 授權彈窗（免 Token）…")
      const res = await apiFetch(
        "/api/v1/authorize",
        {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            client: "Camera Duo Web Remote",
            reason: "Authorize Camera Duo Web Remote Control",
            durationMinutes: 15,
          }),
        },
        base
      )
      const data = await res.json()
      if (data.method === "localhost-bypass") setLocalhostBypass(true)
      appendLog(`授權成功（${data.method || "biometric"}）`)
      setBanner(null)
      await pollStatus(base)
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err)
      appendLog(`授權未完成：${msg}`)
    }
  }, [apiFetch, appendLog, baseUrl, demoMode, endpointInput, localhostBypass, pollStatus])

  const enterDemoMode = React.useCallback(() => {
    setDemoMode(true)
    setConnected(false)
    setStatus(createInitialDemoStatus())
    recStartMsRef.current = null
    setRecElapsedSec(0)
    setBanner({
      text: "互動模擬器模式：可自由測試固定正方形觀景窗直／橫切換、0.5×–10× 變焦、3D/2D 快門與雲台控制。",
    })
    appendLog("已切換至互動模擬器模式")
  }, [appendLog])

  // Dedicated low-latency gimbal velocity sender: never blocks on pollStatus(),
  // drops stale in-flight drag ticks, and always delivers the final (0, 0) stop command!
  const sendGimbalVelocity = React.useCallback(
    async (yawSpeedRadPerSec: number, pitchSpeedRadPerSec: number) => {
      const isStop =
        Math.abs(yawSpeedRadPerSec) < 0.005 &&
        Math.abs(pitchSpeedRadPerSec) < 0.005
      if (demoMode) {
        if (isStop) appendLog("[Demo] DockKit 雲台停止")
        return
      }
      if (!connected) return
      if (!isStop && gimbalInFlightRef.current) {
        // Drop intermediate tick while previous tick is still in flight so queue never backs up
        return
      }
      if (isStop && gimbalInFlightRef.current) {
        gimbalInFlightRef.current.abort()
        gimbalInFlightRef.current = null
      }
      const ctrl = new AbortController()
      gimbalInFlightRef.current = ctrl
      try {
        await apiFetch("/api/v1/command", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            action: "dockkit",
            gimbalAction: "velocity",
            yawSpeedRadPerSec,
            pitchSpeedRadPerSec,
          }),
          signal: ctrl.signal,
        })
      } catch (err) {
        if ((err as { name?: string })?.name !== "AbortError") {
          const msg = err instanceof Error ? err.message : String(err)
          if (msg.includes("401") || msg.includes("403")) {
            setBanner({
              text: "尚未授權雲台控制：請於 iPhone 核准 Face ID / Touch ID 彈窗，或按上方「請求授權」。",
            })
          }
        }
      } finally {
        if (gimbalInFlightRef.current === ctrl) {
          gimbalInFlightRef.current = null
        }
      }
    },
    [apiFetch, appendLog, connected, demoMode]
  )

  const sendCommand = React.useCallback(
    async (payload: Record<string, unknown>) => {
      if (demoMode) {
        setStatus((prev) => {
          const { next, logLine, startedRecording, stoppedRecording } =
            applyDemoMutation(prev, payload)
          if (startedRecording) {
            recStartMsRef.current = Date.now()
            setRecElapsedSec(0)
          }
          if (stoppedRecording) {
            recStartMsRef.current = null
            setRecElapsedSec(0)
          }
          appendLog(logLine)
          return next
        })
        return
      }
      if (!connected) {
        appendLog("尚未連線 iPhone（請先搜尋裝置、輸入位址連線，或切換模擬器）")
        return
      }
      try {
        appendLog(`POST /api/v1/command ${JSON.stringify(payload)}`)
        await apiFetch("/api/v1/command", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(payload),
        })
        await pollStatus()
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err)
        appendLog(`指令失敗：${msg}`)
        if (msg.includes("401") || msg.includes("403")) {
          setBanner({
            text: "尚未授權控制：請於 iPhone 核准 Face ID / Touch ID 彈窗，或按上方「請求授權」（免 Token）。",
          })
        }
      }
    },
    [apiFetch, appendLog, connected, demoMode, pollStatus]
  )

  // Initial boot: ?host= / same-origin :8790 or :8791 / remembered / Demo Mode
  React.useEffect(() => {
    const params = new URLSearchParams(window.location.search)
    const queryToken = params.get("token")
    if (queryToken) {
      setOptionalToken(queryToken)
      tokenRef.current = queryToken
    }
    if (params.get("demo") === "1") {
      enterDemoMode()
      return
    }
    const queryHost = params.get("host")
    if (queryHost) {
      connectToEndpoint(queryHost)
      return
    }
    if (window.location.port === "8790" || window.location.port === "8791") {
      connectToEndpoint(window.location.origin)
      return
    }
    try {
      const saved = localStorage.getItem("cameraduo.remote.lastEndpoint")
      if (saved) setEndpointInput(saved)
    } catch {}
    enterDemoMode()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  // Status polling interval when live-connected (~3 Hz while tracking is active so box glides smoothly!)
  React.useEffect(() => {
    if (!connected || demoMode) return
    const intervalMs = status.camera.subjectTrackingEnabled ? 350 : 900
    const id = window.setInterval(() => {
      pollStatus().catch(() => {
        setConnected(false)
      })
    }, intervalMs)
    return () => window.clearInterval(id)
  }, [connected, demoMode, pollStatus, status.camera.subjectTrackingEnabled])

  // Preview frame polling interval
  React.useEffect(() => {
    if (!connected || demoMode) return
    const ms = Number(previewFpsMs)
    if (!ms || ms <= 0) return
    pollPreview()
    const id = window.setInterval(() => {
      pollPreview()
    }, ms)
    return () => window.clearInterval(id)
  }, [connected, demoMode, previewFpsMs, pollPreview])

  // Demo recording elapsed timer
  React.useEffect(() => {
    if (!demoMode || !status.camera.isRecording) return
    const id = window.setInterval(() => {
      if (recStartMsRef.current) {
        setRecElapsedSec((Date.now() - recStartMsRef.current) / 1000)
      }
    }, 250)
    return () => window.clearInterval(id)
  }, [demoMode, status.camera.isRecording])

  const handleSelectDiscovered = async (dev: DiscoveredDevice) => {
    const ok = await connectToEndpoint(dev.url)
    if (
      ok &&
      !isLocalhostWebapp() &&
      !dev.localhostBypass &&
      !dev.writeUnlocked &&
      !tokenRef.current
    ) {
      await requestBiometricUnlock()
    }
  }

  const c = status.camera
  const isoText = c.liveISO ? `ISO ${Math.round(c.liveISO)}` : "ISO Auto"
  const shutterText = c.liveShutterSpeedFormatted || "Auto"
  const minsLeft = Math.round((c.estimatedSecondsUntilHot || 0) / 60)
  const brightPct = Math.round((c.previewBrightness ?? 1) * 100)
  const batText = c.batteryLevel >= 0 ? `${Math.round(c.batteryLevel * 100)}%` : "--%"
  const gbText =
    typeof c.availableStorageGB === "number"
      ? `${c.availableStorageGB.toFixed(1)} GB`
      : "-- GB"

  return (
    <TooltipProvider>
      <div className={cn("min-h-dvh flex flex-col", theaterMode && "theater-active")}>
        {/* Sticky Optical Bench Topbar */}
        <header className="compact-landscape-topbar sticky top-0 z-30 border-b bg-background/85 backdrop-blur-md safe-topbar">
          <div className="mx-auto flex max-w-7xl flex-wrap items-center justify-between gap-2.5">
            <div className="flex w-full items-center justify-between gap-2 md:w-auto">
              <div className="flex items-center gap-2 min-w-0">
                <span
                  className={cn(
                    "size-2.5 shrink-0 rounded-full transition-colors",
                    c.isRecording
                      ? "bg-[var(--tally-red)]"
                      : demoMode
                        ? "bg-[var(--optical-teal)]"
                        : connected
                          ? "bg-[var(--optic-green)]"
                          : "bg-muted-foreground/50"
                  )}
                />
                <span className="truncate text-sm font-semibold tracking-tight">
                  Camera Duo Remote
                </span>
                <span className="truncate font-mono text-xs text-muted-foreground">
                  {c.isRecording
                    ? demoMode
                      ? "Demo · REC"
                      : "Live · REC"
                    : demoMode
                      ? "Simulator"
                      : connected
                        ? baseUrl.replace(/^https?:\/\//, "")
                        : "Offline"}
                </span>
              </div>

              <div className="flex items-center gap-1.5 md:hidden">
                <Button
                  variant="outline"
                  size="icon-sm"
                  onClick={toggleTheme}
                  aria-label={darkMode ? "切換淺色模式" : "切換深色模式"}
                >
                  {darkMode ? <SunIcon /> : <MoonIcon />}
                </Button>
                <Button
                  variant="outline"
                  size="sm"
                  onClick={() => setConnOpenMobile((v) => !v)}
                  aria-expanded={connOpenMobile}
                >
                  <SlidersIcon data-icon="inline-start" />
                  連線
                </Button>
              </div>
            </div>

            <div
              className={cn(
                "w-full flex-wrap items-center gap-1.5 md:flex md:w-auto md:justify-end",
                connOpenMobile ? "flex" : "hidden"
              )}
            >
              <Button size="sm" onClick={() => setDiscoverOpen(true)}>
                <RadarIcon data-icon="inline-start" />
                搜尋裝置
              </Button>

              <form
                onSubmit={(e) => {
                  e.preventDefault()
                  connectToEndpoint()
                }}
                className="flex min-w-0 flex-1 items-center gap-1.5 md:flex-initial"
              >
                <Input
                  value={endpointInput}
                  onChange={(e) => setEndpointInput(e.target.value)}
                  placeholder="http://192.168.x.x:8790 或 https://…:8791"
                  className="h-8 min-w-[180px] flex-1 font-mono text-xs md:w-64"
                  aria-label="iPhone Camera Duo 位址"
                />
                <Button type="submit" variant="outline" size="sm">
                  <Link2Icon data-icon="inline-start" />
                  連線
                </Button>
              </form>

              {(!localhostBypass || demoMode) && (
                <Button
                  variant="outline"
                  size="sm"
                  onClick={requestBiometricUnlock}
                >
                  <ShieldCheckIcon data-icon="inline-start" />
                  請求授權
                </Button>
              )}

              <Button
                variant={demoMode ? "secondary" : "ghost"}
                size="sm"
                onClick={enterDemoMode}
              >
                <FlaskConicalIcon data-icon="inline-start" />
                模擬器
              </Button>

              <Tooltip>
                <TooltipTrigger
                  render={
                    <Button
                      variant="ghost"
                      size="icon-sm"
                      className="hidden md:inline-flex"
                      onClick={toggleTheme}
                      aria-label={darkMode ? "切換淺色模式" : "切換深色模式"}
                    />
                  }
                >
                  {darkMode ? <SunIcon /> : <MoonIcon />}
                </TooltipTrigger>
                <TooltipContent>
                  {darkMode ? "切換淺色模式" : "切換深色模式"}
                </TooltipContent>
              </Tooltip>
            </div>
          </div>
        </header>

        {/* Contextual Banner */}
        {banner && (
          <div className="mx-auto w-full max-w-7xl pt-3 safe-workspace">
            <Alert className="flex flex-wrap items-center justify-between gap-2 py-2.5">
              <AlertDescription className="text-xs">
                {banner.text}
              </AlertDescription>
              <div className="flex items-center gap-1.5">
                {banner.localUrl && (
                  <Button
                    variant="outline"
                    size="xs"
                    nativeButton={false}
                    render={
                      <a
                        href={banner.localUrl}
                        target="_blank"
                        rel="noopener noreferrer"
                      />
                    }
                  >
                    開啟 iPhone 頁
                    <ExternalLinkIcon data-icon="inline-end" />
                  </Button>
                )}
                {!demoMode && (
                  <Button variant="secondary" size="xs" onClick={enterDemoMode}>
                    模擬器體驗
                  </Button>
                )}
              </div>
            </Alert>
          </div>
        )}

        {/* Main Workspace */}
        <main
          className={cn(
            "compact-landscape-grid mx-auto grid w-full max-w-7xl flex-1 items-start gap-4 py-4 safe-workspace",
            theaterMode
              ? "grid-cols-[minmax(0,1fr)]"
              : "grid-cols-[minmax(0,1fr)] lg:grid-cols-[minmax(0,1.25fr)_minmax(340px,0.9fr)]"
          )}
        >
          {/* Left Column: Square Viewfinder + Shutter Deck + Tabular Telemetry */}
          <div className="flex min-w-0 flex-col gap-3">
            <ViewfinderStage
              camera={c}
              tracker={status.tracker}
              demoMode={demoMode}
              localhostBypass={localhostBypass}
              previewUrl={previewUrl}
              previewFpsMs={previewFpsMs}
              onPreviewFpsChange={setPreviewFpsMs}
              onRefreshNow={() => {
                if (!demoMode) {
                  pollStatus().catch(() => {})
                  pollPreview()
                }
              }}
              onDemoRotate={() => sendCommand({ action: "demo_rotate" })}
              theaterMode={theaterMode}
              onToggleTheater={() => setTheaterMode((v) => !v)}
              recElapsedSec={recElapsedSec}
              onTapFocus={(nx, ny) =>
                sendCommand({ action: "controls", focusX: nx, focusY: ny })
              }
              onDoubleTapPin={(nx, ny) =>
                sendCommand({
                  action: "track",
                  enabled: true,
                  pinX: nx,
                  pinY: ny,
                })
              }
              onClearPin={() => sendCommand({ action: "track", clearPin: true })}
              onZoomChange={(z) => sendCommand({ action: "zoom", zoomFactor: z })}
            />

            <ShutterDeck
              camera={c}
              onShutterPress={() => {
                if (c.isRecording || c.isPaused) {
                  sendCommand({ action: "stop_recording" })
                } else if (isPhotoMediaKind(c.mediaKind)) {
                  sendCommand({ action: "photo" })
                } else {
                  sendCommand({ action: "start_recording" })
                }
              }}
              onPauseToggle={() => sendCommand({ action: "pause_or_resume" })}
              onCapturePhoto={() => sendCommand({ action: "photo" })}
              onZoomChange={(z) => sendCommand({ action: "zoom", zoomFactor: z })}
            />

            {/* Tabular Telemetry Strip */}
            <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
              <div className="flex flex-col gap-0.5 rounded-xl border bg-card px-3 py-2.5">
                <span className="inline-flex items-center gap-1 text-[11px] text-muted-foreground">
                  <GaugeIcon className="size-3" />
                  曝光 / 測光
                </span>
                <span className="truncate font-mono text-xs font-semibold tabular-nums">
                  {isoText} · {shutterText}
                </span>
              </div>

              <div className="flex flex-col gap-0.5 rounded-xl border bg-card px-3 py-2.5">
                <span className="inline-flex items-center gap-1 text-[11px] text-muted-foreground">
                  <ThermometerIcon className="size-3" />
                  溫控 / 續航
                </span>
                <span className="truncate font-mono text-xs font-semibold tabular-nums">
                  {c.thermalLevel || "nominal"} · ~{minsLeft}m
                </span>
              </div>

              <div className="flex flex-col gap-0.5 rounded-xl border bg-card px-3 py-2.5">
                <span className="inline-flex items-center gap-1 text-[11px] text-muted-foreground">
                  <SunIcon className="size-3" />
                  亮度 / AOD
                </span>
                <span className="truncate font-mono text-xs font-semibold tabular-nums">
                  {brightPct}%{c.isPreviewBrightnessLocked ? " (鎖)" : ""} ·{" "}
                  {c.viewfinderPowerSavePhase || "awake"}
                </span>
              </div>

              <div className="flex flex-col gap-0.5 rounded-xl border bg-card px-3 py-2.5">
                <span className="inline-flex items-center gap-1 text-[11px] text-muted-foreground">
                  <BatteryChargingIcon className="size-3" />
                  電量 / 容量
                </span>
                <span className="truncate font-mono text-xs font-semibold tabular-nums">
                  {batText} ·{" "}
                  <HardDriveIcon className="inline size-3 align-text-bottom text-muted-foreground" />{" "}
                  {gbText}
                </span>
              </div>
            </div>
          </div>

          {/* Right Column: Always-Accessible Gimbal Joystick + Structured Operate-Mode Inspector */}
          {!theaterMode && (
            <div className="flex min-w-0 flex-col gap-3">
              <GimbalJoystick
                dockKit={status.dockKit}
                isDocked={c.isDocked}
                onVelocity={sendGimbalVelocity}
                onRecenter={() =>
                  sendCommand({ action: "dockkit", gimbalAction: "recenter" })
                }
              />

              <InspectorRail
                camera={c}
                cinema={status.cinema}
                logs={logs}
                onClearLogs={() => setLogs([])}
                onSendCommand={sendCommand}
              />
            </div>
          )}
        </main>

        {/* Footer */}
        {!theaterMode && (
          <footer className="mx-auto flex w-full max-w-7xl flex-wrap items-center justify-between gap-2 border-t py-4 text-xs text-muted-foreground safe-workspace">
            <div>
              Camera Duo Optical Bench · HTTP <code className="font-mono">:8790</code> /
              Self-Signed HTTPS <code className="font-mono">:8791</code>
            </div>
            <div className="flex items-center gap-4">
              <a href="../index.html" className="hover:text-primary hover:underline">
                專案首頁
              </a>
              <a href="../mcp.html" className="hover:text-primary hover:underline">
                MCP Page
              </a>
              <a
                href="../covpages/index.html"
                className="hover:text-primary hover:underline"
              >
                覆蓋率報告
              </a>
            </div>
          </footer>
        )}

        <DiscoverDialog
          open={discoverOpen}
          onOpenChange={setDiscoverOpen}
          currentEndpoint={endpointInput}
          optionalToken={optionalToken}
          onOptionalTokenChange={setOptionalToken}
          onSelectDevice={handleSelectDiscovered}
        />
      </div>
    </TooltipProvider>
  )
}

export default App
