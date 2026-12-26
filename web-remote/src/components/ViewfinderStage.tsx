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
  SparklesIcon,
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
  onZoomChange: (zoom: number) => void
}

const FPS_ITEMS = [
  { value: "125", label: "8 FPS" },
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
  onZoomChange,
}: ViewfinderStageProps) {
  const frameElRef = React.useRef<HTMLDivElement | null>(null)
  const demoCanvasRef = React.useRef<HTMLCanvasElement | null>(null)
  const liveCanvasRef = React.useRef<HTMLCanvasElement | null>(null)
  const trackerCanvasRef = React.useRef<HTMLCanvasElement | null>(null)
  const prevImgRef = React.useRef<HTMLImageElement | null>(null)
  const currImgRef = React.useRef<HTMLImageElement | null>(null)
  const transitionStartRef = React.useRef<number>(0)
  const lastFrameAtRef = React.useRef<number>(0)
  const frameIntervalRef = React.useRef<number>(350)
  const smoothedBoxesRef = React.useRef<
    Map<string, { x: number; y: number; width: number; height: number }>
  >(new Map())
  const activePointersRef = React.useRef<Map<number, { x: number; y: number }>>(
    new Map()
  )
  const pinchStateRef = React.useRef<{
    startDist: number
    startZoom: number
    didPinch: boolean
  } | null>(null)
  const lastPinchEndedAtRef = React.useRef<number>(0)
  const lastZoomEmitAtRef = React.useRef<number>(0)
  const [gestureZoomHUD, setGestureZoomHUD] = React.useState<number | null>(
    null
  )
  const zoomHudTimerRef = React.useRef<number | null>(null)
  const lastTapRef = React.useRef<number>(0)
  const [smoothInterp, setSmoothInterp] = React.useState<boolean>(() => {
    try {
      return localStorage.getItem("cameraduo.remote.smoothInterp") !== "0"
    } catch {
      return true
    }
  })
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

  const toggleSmoothInterp = () => {
    setSmoothInterp((prev) => {
      const next = !prev
      try {
        localStorage.setItem("cameraduo.remote.smoothInterp", next ? "1" : "0")
      } catch {}
      return next
    })
  }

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

  // Decode incoming live preview frames and render with optional 60fps cross-fade interpolation (補幀)
  React.useEffect(() => {
    if (demoMode || !previewUrl) return
    let cancelled = false
    const img = new Image()
    img.onload = () => {
      if (cancelled) return
      const now = performance.now()
      if (img.naturalWidth > 0 && img.naturalHeight > 0) {
        setNaturalSize((prev) =>
          prev && prev.w === img.naturalWidth && prev.h === img.naturalHeight
            ? prev
            : { w: img.naturalWidth, h: img.naturalHeight }
        )
      }
      if (lastFrameAtRef.current > 0) {
        const dt = now - lastFrameAtRef.current
        frameIntervalRef.current = Math.min(1000, Math.max(80, dt))
      }
      lastFrameAtRef.current = now
      prevImgRef.current = currImgRef.current
      currImgRef.current = img
      transitionStartRef.current = now

      if (!smoothInterp) {
        const canvas = liveCanvasRef.current
        const ctx = canvas?.getContext("2d")
        if (canvas && ctx) {
          ctx.globalAlpha = 1
          ctx.clearRect(0, 0, canvas.width, canvas.height)
          ctx.drawImage(img, 0, 0, canvas.width, canvas.height)
        }
      }
    }
    img.src = previewUrl
    return () => {
      cancelled = true
    }
  }, [demoMode, previewUrl, smoothInterp])

  React.useEffect(() => {
    if (demoMode || !previewUrl) return
    const drawRaw = () => {
      const canvas = liveCanvasRef.current
      const ctx = canvas?.getContext("2d")
      const curr = currImgRef.current
      if (canvas && ctx && curr) {
        ctx.globalAlpha = 1
        ctx.clearRect(0, 0, canvas.width, canvas.height)
        ctx.drawImage(curr, 0, 0, canvas.width, canvas.height)
      }
    }
    if (!smoothInterp) {
      drawRaw()
      return
    }
    let raf = 0
    const renderFrame = (now: number) => {
      const canvas = liveCanvasRef.current
      const ctx = canvas?.getContext("2d")
      const curr = currImgRef.current
      const prev = prevImgRef.current
      if (canvas && ctx && curr) {
        ctx.clearRect(0, 0, canvas.width, canvas.height)
        const sameAspect =
          prev &&
          (prev.naturalWidth > prev.naturalHeight) ===
            (curr.naturalWidth > curr.naturalHeight)
        const blendDur = Math.min(frameIntervalRef.current * 0.72, 220)
        const t = Math.min(
          1,
          Math.max(0, (now - transitionStartRef.current) / Math.max(1, blendDur))
        )
        const eased = 1 - Math.pow(1 - t, 3)
        if (sameAspect && prev && eased < 0.995) {
          ctx.globalAlpha = 1
          ctx.drawImage(prev, 0, 0, canvas.width, canvas.height)
          ctx.globalAlpha = eased
          ctx.drawImage(curr, 0, 0, canvas.width, canvas.height)
          ctx.globalAlpha = 1
        } else {
          ctx.globalAlpha = 1
          ctx.drawImage(curr, 0, 0, canvas.width, canvas.height)
        }
      }
      raf = window.requestAnimationFrame(renderFrame)
    }
    raf = window.requestAnimationFrame(renderFrame)
    return () => window.cancelAnimationFrame(raf)
  }, [demoMode, previewUrl, smoothInterp, bufW, bufH])

  // AI Tracker bounding box overlay (renders BOTH activeTarget and detectedSubjects with optional 60fps lerp!)
  React.useEffect(() => {
    const subjects = [...(tracker?.detectedSubjects || [])]
    if (
      tracker?.activeTarget &&
      !subjects.some(
        (s) => s.id && tracker.activeTarget?.id && s.id === tracker.activeTarget.id
      )
    ) {
      subjects.push(tracker.activeTarget)
    }

    const canvas = trackerCanvasRef.current
    if (!canvas) return
    const ctx = canvas.getContext("2d")
    if (!ctx) return

    if ((!demoMode && !previewUrl) || !camera.subjectTrackingEnabled || !subjects.length) {
      ctx.clearRect(0, 0, canvas.width, canvas.height)
      smoothedBoxesRef.current.clear()
      return
    }

    const activeId = tracker?.activeTarget?.id
    const isPinned = Boolean(camera.isSubjectPinned || tracker?.isUserPinned)
    const isReacquiring = Boolean(tracker?.isReacquiring)

    const drawBoxes = (dtSec: number) => {
      ctx.clearRect(0, 0, canvas.width, canvas.height)
      const alpha = smoothInterp ? 1 - Math.exp(-dtSec * 14) : 1
      for (const item of subjects) {
        const b = item.boundingBox
        if (!b) continue
        const isActive =
          (activeId && item.id === activeId) ||
          (subjects.length === 1 && isPinned)
        const isPinnedActive = isPinned && isActive
        const isHintCandidate = !isPinned
        const isReacquiringGhost = isPinnedActive && isReacquiring
        if (isPinned && !isActive) continue

        const key = item.id || item.label || "target"
        const prev = smoothedBoxesRef.current.get(key)
        const box =
          prev && smoothInterp
            ? {
                x: prev.x + (b.x - prev.x) * alpha,
                y: prev.y + (b.y - prev.y) * alpha,
                width: prev.width + (b.width - prev.width) * alpha,
                height: prev.height + (b.height - prev.height) * alpha,
              }
            : { x: b.x, y: b.y, width: b.width, height: b.height }
        smoothedBoxesRef.current.set(key, box)

        const x = box.x * canvas.width
        const y = box.y * canvas.height
        const w = Math.max(24, box.width * canvas.width)
        const h = Math.max(24, box.height * canvas.height)

        // Match iPhone CameraStudioView reticle design language 1:1:
        // - Unpinned candidate / Reacquiring ghost: dashed Optical Teal frame
        // - Pinned active target: bold solid Optical Teal frame + 4 edge ticks + center pip
        ctx.save()
        ctx.lineCap = "round"
        if (isHintCandidate || isReacquiringGhost) {
          ctx.setLineDash([8, 5])
          ctx.strokeStyle = isReacquiringGhost
            ? "rgba(56, 204, 219, 0.88)"
            : item.regionKind === "salientObject"
              ? "rgba(255, 255, 255, 0.82)"
              : "rgba(56, 204, 219, 0.80)"
          ctx.lineWidth = isReacquiringGhost ? 2.4 : 1.8
          ctx.beginPath()
          ctx.roundRect(x, y, w, h, 8)
          ctx.stroke()
        } else {
          ctx.setLineDash([])
          ctx.strokeStyle = "#38ccdb"
          ctx.lineWidth = 2.8
          ctx.beginPath()
          ctx.roundRect(x, y, w, h, 6)
          ctx.stroke()

          // Precision camera focus-tracking edge ticks + center optical pip
          const cx = x + w / 2
          const cy = y + h / 2
          ctx.fillStyle = "#38ccdb"
          ctx.fillRect(cx - 1.25, y, 2.5, 7)
          ctx.fillRect(cx - 1.25, y + h - 7, 2.5, 7)
          ctx.fillRect(x, cy - 1.25, 7, 2.5)
          ctx.fillRect(x + w - 7, cy - 1.25, 7, 2.5)
          ctx.beginPath()
          ctx.arc(cx, cy, 2.5, 0, Math.PI * 2)
          ctx.fill()
        }
        ctx.restore()

        const baseTag = item.label || item.category || "Target"
        const tag = isPinnedActive
          ? isReacquiringGhost
            ? `重尋 · ${baseTag}`
            : `跟隨 · ${baseTag}`
          : baseTag
        ctx.font = '600 13px -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif'
        const textW = ctx.measureText(tag).width + 14
        ctx.fillStyle = isPinnedActive
          ? "rgba(56, 204, 219, 0.94)"
          : "rgba(0, 0, 0, 0.72)"
        ctx.beginPath()
        ctx.roundRect(x, Math.max(4, y - 26), textW, 22, 6)
        ctx.fill()
        ctx.fillStyle = isPinnedActive ? "#061317" : "#ffffff"
        ctx.fillText(tag, x + 7, Math.max(19, y - 11))
      }
    }

    if (!smoothInterp) {
      drawBoxes(1)
      return
    }
    let raf = 0
    let last = performance.now()
    const tick = (now: number) => {
      const dt = Math.min(0.1, Math.max(0.004, (now - last) / 1000))
      last = now
      drawBoxes(dt)
      raf = window.requestAnimationFrame(tick)
    }
    raf = window.requestAnimationFrame(tick)
    return () => window.cancelAnimationFrame(raf)
  }, [tracker, demoMode, previewUrl, smoothInterp, camera.subjectTrackingEnabled, camera.isSubjectPinned, bufW, bufH])

  const emitGestureZoom = React.useCallback(
    (nextRaw: number) => {
      if (camera.supportsManualZoom === false) return
      const minZ = camera.supportsUltraWideZoom === false ? 1.0 : 0.5
      const clamped = Math.round(Math.min(10, Math.max(minZ, nextRaw)) * 10) / 10
      setGestureZoomHUD(clamped)
      if (zoomHudTimerRef.current) window.clearTimeout(zoomHudTimerRef.current)
      zoomHudTimerRef.current = window.setTimeout(() => {
        setGestureZoomHUD(null)
      }, 900)
      const now = performance.now()
      if (now - lastZoomEmitAtRef.current < 55) return
      lastZoomEmitAtRef.current = now
      onZoomChange(clamped)
    },
    [camera.supportsManualZoom, camera.supportsUltraWideZoom, onZoomChange]
  )

  // Trackpad pinch (ctrlKey + wheel) & mouse wheel zoom directly over viewfinder
  React.useEffect(() => {
    const el = frameElRef.current
    if (!el) return
    const handleWheel = (e: WheelEvent) => {
      if (camera.supportsManualZoom === false) return
      e.preventDefault()
      const current = Number(camera.zoomFactor || 1.0)
      const sensitivity = e.ctrlKey ? 0.012 : 0.0022
      const factor = Math.exp(-e.deltaY * sensitivity)
      emitGestureZoom(current * factor)
    }
    el.addEventListener("wheel", handleWheel, { passive: false })
    return () => el.removeEventListener("wheel", handleWheel)
  }, [camera.supportsManualZoom, camera.zoomFactor, emitGestureZoom])

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (e.pointerType !== "touch") return
    activePointersRef.current.set(e.pointerId, { x: e.clientX, y: e.clientY })
    if (activePointersRef.current.size === 2) {
      const pts = Array.from(activePointersRef.current.values())
      const dist = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
      pinchStateRef.current = {
        startDist: Math.max(10, dist),
        startZoom: Number(camera.zoomFactor || 1.0),
        didPinch: true,
      }
    }
  }

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!activePointersRef.current.has(e.pointerId)) return
    activePointersRef.current.set(e.pointerId, { x: e.clientX, y: e.clientY })
    if (activePointersRef.current.size === 2 && pinchStateRef.current) {
      const pts = Array.from(activePointersRef.current.values())
      const dist = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
      const ratio = dist / pinchStateRef.current.startDist
      emitGestureZoom(pinchStateRef.current.startZoom * ratio)
    }
  }

  const handlePointerEnd = (e: React.PointerEvent<HTMLDivElement>) => {
    activePointersRef.current.delete(e.pointerId)
    if (pinchStateRef.current && activePointersRef.current.size < 2) {
      if (pinchStateRef.current.didPinch) {
        lastPinchEndedAtRef.current = Date.now()
      }
      pinchStateRef.current = null
    }
  }

  const handleStageClick = (e: React.MouseEvent<HTMLDivElement>) => {
    // Suppress accidental tap-to-follow right after a 2-finger pinch gesture!
    if (Date.now() - lastPinchEndedAtRef.current < 320) return
    const rect = e.currentTarget.getBoundingClientRect()
    const nx = Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width))
    const ny = Math.max(0, Math.min(1, (e.clientY - rect.top) / rect.height))

    setReticle({ x: nx * 100, y: ny * 100, visible: true })
    if (reticleTimerRef.current) window.clearTimeout(reticleTimerRef.current)
    reticleTimerRef.current = window.setTimeout(() => {
      setReticle((prev) => ({ ...prev, visible: false }))
    }, 1150)

    // Single tap directly triggers Focus + AI Follow (matching Apple Watch & iPhone 1-tap follow!)
    const xVal = Number(nx.toFixed(3))
    const yVal = Number(ny.toFixed(3))
    onDoubleTapPin(xVal, yVal)
    lastTapRef.current = Date.now()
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
            點擊鎖定 AI 跟隨 · 雙指捏合／滾輪變焦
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

          <Tooltip>
            <TooltipTrigger
              render={
                <Button
                  variant={smoothInterp ? "secondary" : "outline"}
                  size="sm"
                  className={
                    smoothInterp
                      ? "border-[var(--optical-teal)]/50 text-[var(--optical-teal)]"
                      : undefined
                  }
                  onClick={toggleSmoothInterp}
                  aria-pressed={smoothInterp}
                  aria-label={smoothInterp ? "關閉前端補幀平滑" : "開啟前端補幀平滑"}
                />
              }
            >
              <SparklesIcon data-icon="inline-start" />
              {smoothInterp ? "補幀：開" : "補幀：關"}
            </TooltipTrigger>
            <TooltipContent>
              {smoothInterp
                ? "已開啟 60fps 畫面柔化過渡＋追蹤框平滑插值（點擊關閉為原始低延遲畫面）"
                : "已關閉補幀（原始無混合畫面，點擊開啟平滑補幀）"}
            </TooltipContent>
          </Tooltip>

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
            ref={frameElRef}
            className="optical-stage-frame"
            style={{ ...frameStyle, touchAction: "none" }}
            onPointerDown={handlePointerDown}
            onPointerMove={handlePointerMove}
            onPointerUp={handlePointerEnd}
            onPointerCancel={handlePointerEnd}
            onClick={handleStageClick}
            role="button"
            tabIndex={0}
            aria-label="即時觀景窗：點擊鎖定 AI 跟隨，雙指捏合或滾輪縮放變焦"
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
              <canvas
                ref={liveCanvasRef}
                width={bufW}
                height={bufH}
                aria-label="Camera Duo 即時觀景窗"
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

          {/* Transient Pinch / Wheel Zoom Readout HUD */}
          {gestureZoomHUD !== null && (
            <div className="pointer-events-none absolute top-1/2 left-1/2 -translate-x-1/2 -translate-y-1/2 rounded-full border border-[#ffd60a]/70 bg-black/80 px-4 py-1.5 font-mono text-base font-bold tabular-nums text-[#ffd60a] backdrop-blur-md">
              {gestureZoomHUD.toFixed(1)}×
            </div>
          )}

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
