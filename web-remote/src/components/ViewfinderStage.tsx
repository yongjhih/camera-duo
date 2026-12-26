import * as React from "react"
import {
  CrosshairIcon,
  GlassesIcon,
  LockIcon,
  Maximize2Icon,
  Minimize2Icon,
  MoonIcon,
  PauseIcon,
  RefreshCwIcon,
  RotateCwIcon,
  ShieldCheckIcon,
  XIcon,
  ZapIcon,
} from "lucide-react"

import { Button } from "@/components/ui/button"
import {
  Select,
  SelectContent,
  SelectGroup,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select"
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip"
import {
  type CameraStatusSnapshot,
  type TrackerStatus,
  formatMMSS,
} from "@/lib/cameraApi"

interface ViewfinderStageProps {
  camera: CameraStatusSnapshot
  tracker: TrackerStatus
  demoMode: boolean
  localhostBypass: boolean
  previewUrl: string | null
  previewFpsMs: string
  onPreviewFpsChange: (ms: string) => void
  onRefreshNow: () => void
  onDemoRotate: () => void
  theaterMode: boolean
  onToggleTheater: () => void
  recElapsedSec: number
  onTapFocus: (nx: number, ny: number) => void
  onDoubleTapPin: (nx: number, ny: number) => void
  onClearPin: () => void
}

const FPS_ITEMS = [
  { value: "250", label: "4 FPS" },
  { value: "500", label: "2 FPS" },
  { value: "1000", label: "1 FPS" },
  { value: "0", label: "暫停預覽" },
]

export function ViewfinderStage({
  camera,
  tracker,
  demoMode,
  localhostBypass,
  previewUrl,
  previewFpsMs,
  onPreviewFpsChange,
  onRefreshNow,
  onDemoRotate,
  theaterMode,
  onToggleTheater,
  recElapsedSec,
  onTapFocus,
  onDoubleTapPin,
  onClearPin,
}: ViewfinderStageProps) {
  const demoCanvasRef = React.useRef<HTMLCanvasElement | null>(null)
  const trackerCanvasRef = React.useRef<HTMLCanvasElement | null>(null)
  const lastTapRef = React.useRef<number>(0)
  const [naturalSize, setNaturalSize] = React.useState<{
    w: number
    h: number
  } | null>(null)
  const [reticle, setReticle] = React.useState<{
    x: number
    y: number
    visible: boolean
  }>({ x: 50, y: 50, visible: false })
  const reticleTimerRef = React.useRef<number | null>(null)

  // Derive real-time stream aspect ratio (live JPEG natural dims take priority over telemetry)
  const srcW = !demoMode && naturalSize ? naturalSize.w : camera.isLandscape ? 16 : 9
  const srcH = !demoMode && naturalSize ? naturalSize.h : camera.isLandscape ? 9 : 16
  const isPortraitFrame = srcH > srcW

  const frameStyle: React.CSSProperties = isPortraitFrame
    ? {
        width: `${((srcW / srcH) * 100).toFixed(3)}%`,
        height: "100%",
      }
    : {
        width: "100%",
        height: `${((srcH / srcW) * 100).toFixed(3)}%`,
      }

  const bufW = isPortraitFrame ? 540 : 960
  const bufH = isPortraitFrame ? 960 : 540

  // Animated Demo Simulator Viewfinder
  React.useEffect(() => {
    if (!demoMode) return
    let raf = 0
    const draw = () => {
      const canvas = demoCanvasRef.current
      if (!canvas) return
      const ctx = canvas.getContext("2d")
      if (!ctx) return
      const w = canvas.width
      const h = canvas.height
      const t = Date.now() / 1000
      const z = camera.zoomFactor || 1.0

      const grad = ctx.createLinearGradient(0, 0, w, h)
      grad.addColorStop(0, "#091520")
      grad.addColorStop(0.55, "#112636")
      grad.addColorStop(1, "#090f17")
      ctx.fillStyle = grad
      ctx.fillRect(0, 0, w, h)

      ctx.save()
      ctx.translate(w / 2, h / 2)
      const scale = Math.min(2.6, Math.max(0.65, Math.sqrt(z)))
      ctx.scale(scale, scale)

      // Optical bench alignment grid
      ctx.strokeStyle = "rgba(56, 204, 219, 0.14)"
      ctx.lineWidth = 1
      for (let gx = -w; gx <= w; gx += 80) {
        ctx.beginPath()
        ctx.moveTo(gx, -h)
        ctx.lineTo(gx, h)
        ctx.stroke()
      }
      for (let gy = -h; gy <= h; gy += 60) {
        ctx.beginPath()
        ctx.moveTo(-w, gy)
        ctx.lineTo(w, gy)
        ctx.stroke()
      }

      // Subtle center horizon reticle
      ctx.strokeStyle = "rgba(255, 255, 255, 0.22)"
      ctx.lineWidth = 1.5
      ctx.beginPath()
      ctx.moveTo(-26, 0)
      ctx.lineTo(-8, 0)
      ctx.moveTo(8, 0)
      ctx.lineTo(26, 0)
      ctx.stroke()

      // Moving subject silhouette
      const sx = Math.sin(t * 0.65) * (isPortraitFrame ? 55 : 95)
      const sy = Math.cos(t * 0.45) * 16
      ctx.fillStyle = "rgba(56, 204, 219, 0.24)"
      ctx.beginPath()
      ctx.arc(sx, sy - 42, 32, 0, Math.PI * 2)
      ctx.fill()
      ctx.beginPath()
      ctx.roundRect(sx - 48, sy, 96, 92, 22)
      ctx.fill()
      ctx.restore()

      raf = window.requestAnimationFrame(draw)
    }
    raf = window.requestAnimationFrame(draw)
    return () => window.cancelAnimationFrame(raf)
  }, [demoMode, camera.zoomFactor, isPortraitFrame, bufW, bufH])

  // AI Tracker bounding box overlay (only when actively streaming or in Demo mode)
  React.useEffect(() => {
    const canvas = trackerCanvasRef.current
    if (!canvas) return
    const ctx = canvas.getContext("2d")
    if (!ctx) return
    ctx.clearRect(0, 0, canvas.width, canvas.height)
    const list = tracker?.detectedSubjects || []
    if ((!demoMode && !previewUrl) || !camera.subjectTrackingEnabled || !list.length) {
      return
    }

    for (const item of list) {
      const b = item.boundingBox
      if (!b) continue
      const x = b.x * canvas.width
      const y = b.y * canvas.height
      const w = b.width * canvas.width
      const h = b.height * canvas.height
      ctx.strokeStyle = camera.isSubjectPinned ? "#ffd60a" : "#38ccdb"
      ctx.lineWidth = 3
      ctx.beginPath()
      ctx.roundRect(x, y, w, h, 8)
      ctx.stroke()

      const tag = item.label || item.category || "Target"
      ctx.font = '600 13px -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif'
      const textW = ctx.measureText(tag).width + 14
      ctx.fillStyle = camera.isSubjectPinned
        ? "rgba(255, 214, 10, 0.92)"
        : "rgba(0, 0, 0, 0.72)"
      ctx.beginPath()
      ctx.roundRect(x, Math.max(4, y - 26), textW, 22, 6)
      ctx.fill()
      ctx.fillStyle = camera.isSubjectPinned ? "#000000" : "#ffffff"
      ctx.fillText(tag, x + 7, Math.max(19, y - 11))
    }
  }, [tracker, camera.subjectTrackingEnabled, camera.isSubjectPinned, bufW, bufH])

  const handleStageClick = (e: React.MouseEvent<HTMLDivElement>) => {
    const rect = e.currentTarget.getBoundingClientRect()
    const nx = Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width))
    const ny = Math.max(0, Math.min(1, (e.clientY - rect.top) / rect.height))

    setReticle({ x: nx * 100, y: ny * 100, visible: true })
    if (reticleTimerRef.current) window.clearTimeout(reticleTimerRef.current)
    reticleTimerRef.current = window.setTimeout(() => {
      setReticle((prev) => ({ ...prev, visible: false }))
    }, 1150)

    const now = Date.now()
    if (now - lastTapRef.current < 340) {
      onDoubleTapPin(Number(nx.toFixed(3)), Number(ny.toFixed(3)))
    } else {
      onTapFocus(Number(nx.toFixed(3)), Number(ny.toFixed(3)))
    }
    lastTapRef.current = now
  }

  const isRec = camera.isRecording
  const isPaused = camera.isPaused
  const isActive = isRec || isPaused
  const is3D = camera.isCapturingSpatial3D
  const zoomNum = Number(camera.zoomFactor || 1.0)
  const zoomText = `${zoomNum.toFixed(zoomNum % 1 === 0 ? 0 : 1)}×`

  return (
    <div className="flex flex-col gap-3">
      {/* Stage Toolbar */}
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2 min-w-0">
          <h2 className="text-sm font-semibold tracking-tight text-foreground">
            即時觀景窗
          </h2>
          <span className="hidden sm:inline text-xs text-muted-foreground">
            單擊對焦 · 雙擊鎖定 AI 跟隨
          </span>
        </div>

        <div className="flex flex-wrap items-center gap-1.5">
          {demoMode && (
            <Button
              variant="outline"
              size="sm"
              onClick={onDemoRotate}
              aria-label="切換模擬器直向或橫向"
            >
              <RotateCwIcon data-icon="inline-start" />
              {camera.isLandscape ? "切直向 9:16" : "切橫向 16:9"}
            </Button>
          )}

          <Select
            items={FPS_ITEMS}
            value={previewFpsMs}
            onValueChange={(v) => {
              if (v) onPreviewFpsChange(v)
            }}
          >
            <SelectTrigger size="sm" className="w-[104px]" aria-label="預覽更新頻率">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectGroup>
                {FPS_ITEMS.map((item) => (
                  <SelectItem key={item.value} value={item.value}>
                    {item.label}
                  </SelectItem>
                ))}
              </SelectGroup>
            </SelectContent>
          </Select>

          <Tooltip>
            <TooltipTrigger
              render={
                <Button
                  variant="outline"
                  size="icon-sm"
                  onClick={onRefreshNow}
                  aria-label="立即同步畫面與狀態"
                />
              }
            >
              <RefreshCwIcon />
            </TooltipTrigger>
            <TooltipContent>立即同步</TooltipContent>
          </Tooltip>

          <Tooltip>
            <TooltipTrigger
              render={
                <Button
                  variant={theaterMode ? "default" : "outline"}
                  size="icon-sm"
                  onClick={onToggleTheater}
                  aria-label={theaterMode ? "退出專注檢視" : "切換專注檢視"}
                />
              }
            >
              {theaterMode ? <Minimize2Icon /> : <Maximize2Icon />}
            </TooltipTrigger>
            <TooltipContent>{theaterMode ? "退出專注檢視" : "專注檢視"}</TooltipContent>
          </Tooltip>
        </div>
      </div>

      {/* Fixed 1:1 Square Optical Black Arena — Zero Layout Shift on Live Rotation */}
      <div className="optical-stage-shell">
        <div className="optical-stage-square">
          <div
            className="optical-stage-frame"
            style={frameStyle}
            onClick={handleStageClick}
            role="button"
            tabIndex={0}
            aria-label="即時觀景窗：單擊對焦，雙擊鎖定 AI 追蹤目標"
            onKeyDown={(e) => {
              if (e.key === "Enter" || e.key === " ") {
                e.preventDefault()
                onTapFocus(0.5, 0.5)
              }
            }}
          >
            {demoMode ? (
              <canvas
                ref={demoCanvasRef}
                width={bufW}
                height={bufH}
                className="absolute inset-0 size-full object-contain"
              />
            ) : previewUrl ? (
              <img
                src={previewUrl}
                alt="Camera Duo 即時觀景窗"
                onLoad={(e) => {
                  const img = e.currentTarget
                  if (img.naturalWidth > 0 && img.naturalHeight > 0) {
                    setNaturalSize({ w: img.naturalWidth, h: img.naturalHeight })
                  }
                }}
                className="absolute inset-0 size-full object-contain"
              />
            ) : (
              <div className="absolute inset-0 flex flex-col items-center justify-center gap-2 text-center px-4 text-white/60">
                <GlassesIcon className="size-7 text-[#38ccdb]" />
                <span className="text-xs font-medium">等待 iPhone 即時串流畫面…</span>
              </div>
            )}

            <canvas
              ref={trackerCanvasRef}
              width={bufW}
              height={bufH}
              className="pointer-events-none absolute inset-0 size-full object-contain"
            />

            {/* Tap Focus Reticle (matches iOS & Watch amber squircle) */}
            <div
              className="pointer-events-none absolute size-14 -translate-x-1/2 -translate-y-1/2 rounded-lg border-2 border-[#ffd60a] transition-opacity duration-200"
              style={{
                left: `${reticle.x}%`,
                top: `${reticle.y}%`,
                opacity: reticle.visible ? 1 : 0,
              }}
            />
          </div>

          {/* Top Optical HUD Capsules — fixed inside outer square so Portrait never crushes pills */}
          <div className="pointer-events-none absolute inset-x-2 top-2 flex items-start justify-between gap-1.5">
            <div className="flex flex-wrap items-center gap-1">
              <span
                className={
                  is3D
                    ? "inline-flex items-center gap-1 rounded-full border border-[#38ccdb]/70 bg-black/75 px-2 py-0.5 text-[10px] font-semibold tabular-nums text-[#38ccdb] backdrop-blur-md sm:px-2.5 sm:py-1 sm:text-[11px]"
                    : "inline-flex items-center gap-1 rounded-full border border-white/15 bg-black/75 px-2 py-0.5 text-[10px] font-semibold tabular-nums text-white backdrop-blur-md sm:px-2.5 sm:py-1 sm:text-[11px]"
                }
              >
                <GlassesIcon className="size-3" />
                {is3D
                  ? "Vision Pro 3D"
                  : isPortraitFrame
                    ? "Portrait 2D"
                    : "Landscape 2D"}
              </span>

              <span className="hidden lg:inline-flex items-center rounded-full border border-white/15 bg-black/75 px-2 py-0.5 text-[10px] font-medium tabular-nums text-white/90 backdrop-blur-md sm:px-2.5 sm:py-1 sm:text-[11px]">
                {camera.activeProfileName || `${camera.resolution} ${camera.frameRate}p`}
              </span>

              <span className="hidden xl:inline-flex items-center rounded-full border border-white/15 bg-black/75 px-2.5 py-1 text-[11px] font-mono font-medium tabular-nums text-white/90 backdrop-blur-md">
                {camera.equivalentFocalLengthMm || Math.round(24 * zoomNum)}mm · {zoomText}
              </span>
            </div>

            <div className="flex flex-wrap items-center justify-end gap-1">
              {isActive && (
                <span
                  className={
                    isRec
                      ? "inline-flex items-center gap-1 rounded-full border border-[#ff453a] bg-[#ff453a]/90 px-2 py-0.5 text-[10px] font-bold font-mono tabular-nums text-white sm:px-2.5 sm:py-1 sm:text-[11px]"
                      : "inline-flex items-center gap-1 rounded-full border border-[#ffd60a] bg-[#ffd60a]/25 px-2 py-0.5 text-[10px] font-bold font-mono tabular-nums text-[#ffd60a] backdrop-blur-md sm:px-2.5 sm:py-1 sm:text-[11px]"
                  }
                >
                  {isRec ? (
                    <>
                      <span className="size-1.5 rounded-full bg-white" />
                      REC {demoMode ? formatMMSS(recElapsedSec) : "LIVE"}
                    </>
                  ) : (
                    <>
                      <PauseIcon className="size-3" />
                      PAUSED
                    </>
                  )}
                </span>
              )}

              {localhostBypass && !demoMode ? (
                <span className="inline-flex items-center gap-1 rounded-full border border-[#38ccdb]/50 bg-black/75 px-2 py-0.5 text-[10px] font-medium text-[#38ccdb] backdrop-blur-md sm:px-2.5 sm:py-1 sm:text-[11px]">
                  <ZapIcon className="size-3" />
                  Localhost
                </span>
              ) : camera.mcpWriteUnlocked ? (
                <span className="inline-flex items-center gap-1 rounded-full border border-white/20 bg-black/75 px-2 py-0.5 text-[10px] font-medium tabular-nums text-white/90 backdrop-blur-md sm:px-2.5 sm:py-1 sm:text-[11px]">
                  <ShieldCheckIcon className="size-3 text-[#32d74b]" />
                  {Math.max(1, Math.ceil((camera.mcpWriteUnlockRemainingSeconds || 0) / 60))}m
                </span>
              ) : null}
            </div>
          </div>

          {/* Watch-consistent Pinned Tracking Target Pill */}
          {camera.isSubjectPinned && (
            <button
              type="button"
              onClick={onClearPin}
              className="absolute bottom-3 left-1/2 -translate-x-1/2 inline-flex items-center gap-1.5 rounded-full bg-[#ffd60a] px-3 py-1 text-xs font-semibold text-black transition-opacity hover:opacity-90"
              aria-label="取消鎖定追蹤目標"
            >
              <CrosshairIcon className="size-3.5" />
              <span>{camera.activeTrackedSubject || "跟隨中"}</span>
              <XIcon className="size-3.5" />
            </button>
          )}

          {/* Always-On OLED Blackout / Lock Dark Screen Veil */}
          {camera.isPreviewBlackoutActive && (
            <div className="pointer-events-none absolute inset-0 flex flex-col items-center justify-center gap-2 bg-black/90 p-6 text-center">
              {camera.isBlackoutScreenLocked ? (
                <LockIcon className="size-7 text-[#ffd60a]" />
              ) : (
                <MoonIcon className="size-7 text-[#38ccdb]" />
              )}
              <div className="text-sm font-semibold text-white">
                {camera.isBlackoutScreenLocked
                  ? "iPhone 鎖定暗屏中（防誤觸）"
                  : "iPhone Always-On OLED 黑屏省電中（5m 漸暗）"}
              </div>
              <p className="max-w-xs text-xs text-white/65">
                {camera.isBlackoutScreenLocked
                  ? "實體鍵與單擊均已鎖定；可於 iPhone 滑動解鎖，或於右側遙控解除。"
                  : "錄影、跟焦測光與雲台追蹤持續運作；可由右側隨時喚醒觀景窗。"}
              </p>
            </div>
          )}
        </div>
      </div>
    </div>
  )
}
